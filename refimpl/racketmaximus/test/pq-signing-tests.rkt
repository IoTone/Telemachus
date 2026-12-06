#lang racket/base

;; test/pq-signing-tests.rkt — ML-DSA-87 for anchor receipts (ANCHOR-11…15).
;;
;;   raco test test/pq-signing-tests.rkt
;;
;; THE ORACLE IS THE `openssl` COMMAND LINE, never a recalled vector: the public
;; key it derives from the same seed must equal ours, and it must accept the
;; signature we made. A box without `openssl` SKIPS those two cases AND SAYS SO.
;;
;; THE CASE THAT MATTERS FOR THE RECEIPTS is the forged-Ed25519 one: a v2
;; receipt whose Ed25519 signature is valid but whose ML-DSA signature is not
;; must fail. That is what makes the second signature protect anything.

(require rackunit racket/file racket/port racket/string racket/system racket/list json
         db-kit/portable db-kit/migrate
         (only-in "../config.rkt" tmach-env)
         "../domain/db/migrations.rkt"
         "db-fixture.rkt"
         "../domain/authz/authz.rkt"
         "../domain/audit/anchor.rkt"
         "../domain/authz/pq-signing.rkt"
         (only-in "../domain/authz/signing.rkt" bytes->hex hex->bytes ed25519-sign))

(define SEED (hex->bytes "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"))
(define KEY "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
(define PQ-KEY "7f6e5d4c3b2a19087f6e5d4c3b2a19087f6e5d4c3b2a19087f6e5d4c3b2a1908")
(define OTHER-PQ "0f1e2d3c4b5a69780f1e2d3c4b5a69780f1e2d3c4b5a69780f1e2d3c4b5a6978")

(define (with-env name value thunk)
  (define saved (getenv name))
  (dynamic-wind (lambda () (putenv name value))
                thunk
                (lambda () (putenv name (or saved "")))))
(define (with-keys ed pq thunk)
  (with-env "TMACH_ANCHOR_KEY" (or ed "")
    (lambda () (with-env "TMACH_ANCHOR_PQ_KEY" (or pq "") thunk))))

(define openssl-bin (find-executable-path "openssl"))
(define dir (make-temporary-directory "tmach-pq-~a"))
(define (run-openssl . args)
  (parameterize ([current-error-port (open-output-nowhere)])
    (apply system* openssl-bin args)))

;; ---- the primitive ---------------------------------------------------------------
(test-case "sizes, determinism, a round trip, and a tamper"
  (define pk (mldsa87-public-key SEED))
  (check-equal? (bytes-length pk) MLDSA87-PUBLIC-KEY-BYTES)
  (check-equal? pk (mldsa87-public-key SEED) "the same seed must give the same key")
  (define msg #"telemachus.anchor.v2 payload")
  (define sig (mldsa87-sign SEED msg))
  (check-equal? (bytes-length sig) MLDSA87-SIGNATURE-BYTES)
  (check-true (mldsa87-verify? pk msg sig))
  (check-false (mldsa87-verify? pk #"telemachus.anchor.v2 payloaD" sig))
  (check-false (mldsa87-verify? (mldsa87-public-key (hex->bytes OTHER-PQ)) msg sig))
  (check-false (mldsa87-verify? pk msg (subbytes sig 1)) "a short signature is #f, not a raise")
  (check-false (mldsa87-verify? #"nonsense" msg sig)))

(cond
  [(not openssl-bin)
   (printf "pq-signing-tests: SKIPPED the openssl cross-checks — no openssl on PATH\n")]
  [else
   (test-case "openssl derives the same public key from the same seed"
     (define key-pem (build-path dir "k.pem"))
     (define pub-der (build-path dir "p.der"))
     (check-true (run-openssl "genpkey" "-algorithm" MLDSA87-NAME
                              "-pkeyopt" (string-append "hexseed:" (bytes->hex SEED))
                              "-out" (path->string key-pem)))
     (check-true (run-openssl "pkey" "-in" (path->string key-pem) "-pubout"
                              "-outform" "DER" "-out" (path->string pub-der)))
     ;; a SubjectPublicKeyInfo ends with the raw key as its BIT STRING's contents
     (define der (file->bytes pub-der))
     (check-equal? (subbytes der (- (bytes-length der) MLDSA87-PUBLIC-KEY-BYTES))
                   (mldsa87-public-key SEED)))

   (test-case "openssl accepts our signature, and refuses it on other bytes"
     (define key-pem (build-path dir "k2.pem"))
     (define pub-pem (build-path dir "p2.pem"))
     (define msg-f (build-path dir "m.bin"))
     (define sig-f (build-path dir "s.bin"))
     (define msg #"a receipt payload, as a retainer would hold it")
     (run-openssl "genpkey" "-algorithm" MLDSA87-NAME
                  "-pkeyopt" (string-append "hexseed:" (bytes->hex SEED)) "-out" (path->string key-pem))
     (run-openssl "pkey" "-in" (path->string key-pem) "-pubout" "-out" (path->string pub-pem))
     (call-with-output-file msg-f #:exists 'truncate (lambda (o) (write-bytes msg o)))
     (call-with-output-file sig-f #:exists 'truncate (lambda (o) (write-bytes (mldsa87-sign SEED msg) o)))
     (check-true (run-openssl "pkeyutl" "-verify" "-rawin" "-pubin" "-inkey" (path->string pub-pem)
                              "-in" (path->string msg-f) "-sigfile" (path->string sig-f)))
     (call-with-output-file msg-f #:exists 'truncate (lambda (o) (write-bytes #"other bytes" o)))
     (check-false (run-openssl "pkeyutl" "-verify" "-rawin" "-pubin" "-inkey" (path->string pub-pem)
                               "-in" (path->string msg-f) "-sigfile" (path->string sig-f))))])

(test-case "a malformed TMACH_ANCHOR_PQ_KEY is refused, never ignored"
  (with-env "TMACH_ANCHOR_PQ_KEY" "not-hex"
    (lambda () (check-exn #rx"64 hex" anchor-pq-seed)))
  (with-env "TMACH_ANCHOR_PQ_KEY" ""
    (lambda () (check-false (anchor-pq-seed)))))

;; ---- the receipts ----------------------------------------------------------------
(define (fresh)
  (define conn (fresh-db #:migrate? #f))
  (migrate! conn all-migrations)
  conn)
(define (entries! conn n)
  (for ([i (in-range n)])
    (audit! conn #:action "repo.read" #:actor-type "user" #:actor-id "u1" #:team-id "t1"
            #:org-id "o1" #:resource-type "repo" #:resource-id (format "obj-~a" i) #:result "ok")))
(define (retain conn)
  (define out (open-output-string))
  (anchor-export-jsonl conn out)
  (for/list ([l (in-list (string-split (get-output-string out) "\n"))]
             #:unless (string=? (string-trim l) ""))
    (string->jsexpr l)))
(define PQ-PUB (bytes->hex (mldsa87-public-key (hex->bytes PQ-KEY))))

(test-case "with no post-quantum key a receipt is v1, exactly as before"
  (with-keys KEY #f (lambda ()
    (define conn (fresh)) (entries! conn 2)
    (define r (anchor-emit! conn))
    (check-true (string-prefix? (hash-ref r 'payload) (format "[~s" ANCHOR-VERSION)))
    (check-equal? (hash-ref r 'pq_signature) 'null)
    (define v (anchor-verify-series (retain conn)))
    (check-true (hash-ref v 'ok))
    (check-equal? (hash-ref v 'post_quantum_from) 'null)
    (check-false (hash-ref v 'pq_verified)))))

(test-case "with both keys a receipt is v2, signed twice, and verifies against both keys"
  (with-keys KEY PQ-KEY (lambda ()
    (define conn (fresh)) (entries! conn 2)
    (anchor-emit! conn) (entries! conn 1) (anchor-emit! conn)
    (define rs (retain conn))
    (check-equal? (length rs) 2)
    (check-true (for/and ([r rs]) (string-prefix? (hash-ref r 'payload) (format "[~s" ANCHOR-VERSION-PQ))))
    (check-equal? (hash-ref (car rs) 'pq_public_key) PQ-PUB)
    (define v (anchor-verify-series rs #:pq-public-key PQ-PUB))
    (check-true (hash-ref v 'ok) (format "~a" (hash-ref v 'problem)))
    (check-equal? (hash-ref v 'post_quantum_from) 1)
    (check-true (hash-ref v 'pq_verified))
    ;; a key supplied out of band that is not the signer's fails
    (define w (anchor-verify-series rs #:pq-public-key (bytes->hex (mldsa87-public-key (hex->bytes OTHER-PQ)))))
    (check-false (hash-ref w 'ok))
    (check-true (string-contains? (hash-ref w 'problem) "expected post-quantum key")))))

(test-case "a valid Ed25519 signature does not rescue a forged ML-DSA one"
  (with-keys KEY PQ-KEY (lambda ()
    (define conn (fresh)) (entries! conn 2)
    (anchor-emit! conn)
    (define r (car (retain conn)))
    ;; the forger's case: change the payload, re-sign with Ed25519 (which they
    ;; can), keep the old ML-DSA signature (which they cannot make)
    (define emitted (number->string (list-ref (string->jsexpr (hash-ref r 'payload)) 4)))
    (define payload2 (string-replace (hash-ref r 'payload) emitted
                                     (number->string (add1 (string->number emitted))) #:all? #f))
    (check-false (equal? payload2 (hash-ref r 'payload)) "the forgery must change the payload")
    (define forged (hash-set* r 'payload payload2
                              'hash 'null
                              'signature (bytes->hex (ed25519-sign (hex->bytes KEY)
                                                                   (string->bytes/utf-8 payload2)))))
    (define v (anchor-verify-series (list (hash-remove forged 'hash))))
    (check-false (hash-ref v 'ok))
    (check-true (string-contains? (hash-ref v 'problem) "post-quantum signature")))))

(test-case "a series may move from v1 to v2, and may not move back"
  (define conn (fresh))
  (entries! conn 1)
  (with-keys KEY #f (lambda () (anchor-emit! conn)))
  (with-keys KEY PQ-KEY (lambda () (entries! conn 1) (anchor-emit! conn)))
  (with-keys KEY #f (lambda () (entries! conn 1) (anchor-emit! conn)))
  (define rs (retain conn))
  (define up (anchor-verify-series (take rs 2) #:pq-public-key PQ-PUB))
  (check-true (hash-ref up 'ok) "v1 then v2 is the transition")
  (check-equal? (hash-ref up 'post_quantum_from) 2)
  (define down (anchor-verify-series rs))
  (check-false (hash-ref down 'ok))
  (check-equal? (hash-ref down 'broken_at) 3)
  (check-true (string-contains? (hash-ref down 'problem) "drops the post-quantum signature")))
