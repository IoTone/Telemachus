#lang racket/base

;; test/pq-signing-tests.rkt — ML-DSA-87 for anchor receipts (ANCHOR-11…16).
;;
;;   raco test test/pq-signing-tests.rkt
;;
;; THE ORACLE IS THE `openssl` COMMAND LINE, never a recalled vector: the public
;; key it derives from the same seed must equal ours, and it must accept the
;; signature we made. A box without `openssl` SKIPS those two cases AND SAYS SO.
;;
;; ANCHOR-16: receipts are v3, ML-DSA-87 only, and nothing in the tree signs
;; classically any more. Older receipts are still READ, so the cases below build
;; v1 and v2 receipts BY HAND — field for field as those versions wrote them —
;; and check that a v2 is verified on its ML-DSA half alone, that a v1 is walked
;; but never called verified, and that a version never moves backwards.

(require rackunit racket/file racket/port racket/string racket/system racket/list json
         db-kit/portable db-kit/migrate
         (only-in "../config.rkt" tmach-env)
         "../domain/db/migrations.rkt"
         "db-fixture.rkt"
         "../domain/authz/authz.rkt"
         "../domain/audit/anchor.rkt"
         "../domain/authz/pq-signing.rkt"
         (only-in sha2-kit sha256-hex))

(define SEED (hex->bytes "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"))
(define RETIRED "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
(define PQ-KEY "7f6e5d4c3b2a19087f6e5d4c3b2a19087f6e5d4c3b2a19087f6e5d4c3b2a1908")
(define OTHER-PQ "0f1e2d3c4b5a69780f1e2d3c4b5a69780f1e2d3c4b5a69780f1e2d3c4b5a6978")

(define (with-env name value thunk)
  (define saved (getenv name))
  (dynamic-wind (lambda () (putenv name value))
                thunk
                (lambda () (putenv name (or saved "")))))
(define (with-keys retired pq thunk)
  (with-env "TMACH_ANCHOR_KEY" (or retired "")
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

(test-case "the retired key alone emits nothing, and says why"
  (with-keys RETIRED #f (lambda ()
    (define conn (fresh)) (entries! conn 2)
    (define st (anchor-status conn))
    (check-false (hash-ref st 'enabled))
    (check-true (hash-ref st 'retired_key_set))
    (check-exn (lambda (e) (and (regexp-match? #rx"TMACH_ANCHOR_PQ_KEY" (exn-message e))
                                (regexp-match? #rx"retired" (exn-message e))))
               (lambda () (anchor-emit! conn)))
    (check-equal? (anchor-receipt-count conn) 0))))

(test-case "a receipt is v3, signed once with ML-DSA-87, and verifies against that key"
  (with-keys #f PQ-KEY (lambda ()
    (define conn (fresh)) (entries! conn 2)
    (anchor-emit! conn) (entries! conn 1) (anchor-emit! conn)
    (define rs (retain conn))
    (check-equal? (length rs) 2)
    (check-true (for/and ([r rs]) (string-prefix? (hash-ref r 'payload) (format "[~s" ANCHOR-VERSION))))
    (check-equal? ANCHOR-VERSION "telemachus.anchor.v3")
    (check-equal? (hash-ref (car rs) 'public_key) PQ-PUB "the one key is the ML-DSA-87 key")
    (check-equal? (hash-ref (car rs) 'pq_signature) 'null "no second signature on a v3 row")
    (check-equal? (bytes-length (hex->bytes (hash-ref (car rs) 'signature))) MLDSA87-SIGNATURE-BYTES)
    (define v (anchor-verify-series rs #:public-key PQ-PUB))
    (check-true (hash-ref v 'ok) (format "~a" (hash-ref v 'problem)))
    (check-true (hash-ref v 'verified))
    (check-equal? (hash-ref v 'post_quantum_from) 1)
    (check-equal? (hash-ref v 'legacy_unchecked) '())
    ;; v2's flag name means the same thing
    (check-true (hash-ref (anchor-verify-series rs #:pq-public-key PQ-PUB) 'verified))
    ;; a key supplied out of band that is not the signer's fails
    (define w (anchor-verify-series rs #:public-key (bytes->hex (mldsa87-public-key (hex->bytes OTHER-PQ)))))
    (check-false (hash-ref w 'ok))
    (check-true (string-contains? (hash-ref w 'problem) "not signed by the expected key")))))

;; ---- older receipts, built by hand ------------------------------------------------
;; Exactly the fields each version wrote. The classical signature and key are
;; placeholders: this build cannot make or check one, which is the point.
(define CLASSICAL-PK (make-string 64 #\a))
(define CLASSICAL-SIG (make-string 128 #\b))
(define ROWS '(("audit" "o1" "1111111111111111111111111111111111111111111111111111111111111111" 3)))
(define IID "11111111-2222-4333-8444-555555555555")

;; -> a receipt jsexpr. `prev` is the previous receipt (for prev_hash), or #f.
(define (receipt version seq prev #:emitted [emitted (+ 1700000000 seq)])
  (define prev-hash (and prev (hash-ref prev 'hash)))
  (define payload
    (jsexpr->string
     (case version
       [("telemachus.anchor.v1") (list version IID seq (or prev-hash "") emitted CLASSICAL-PK ROWS)]
       [("telemachus.anchor.v2") (list version IID seq (or prev-hash "") emitted CLASSICAL-PK PQ-PUB ROWS)]
       [else (list version IID seq (or prev-hash "") emitted PQ-PUB ROWS)])))
  (define pqsig (bytes->hex (mldsa87-sign (hex->bytes PQ-KEY) (string->bytes/utf-8 payload))))
  (define v3? (equal? version ANCHOR-VERSION))
  (hasheq 'seq seq 'prev_hash (or prev-hash 'null)
          'hash (sha256-hex (string->bytes/utf-8 payload))
          'payload payload
          'signature (if v3? pqsig CLASSICAL-SIG)
          'public_key (if v3? PQ-PUB CLASSICAL-PK)
          'pq_signature (if (equal? version ANCHOR-VERSION-V2) pqsig 'null)
          'pq_public_key (if (equal? version ANCHOR-VERSION-V2) PQ-PUB 'null)))

(define (series . versions)
  (let loop ([vs versions] [prev #f] [seq 1] [out '()])
    (if (null? vs)
        (reverse out)
        (let ([r (receipt (car vs) seq prev)])
          (loop (cdr vs) r (add1 seq) (cons r out))))))

(test-case "a v2 receipt is verified on its ML-DSA-87 signature alone"
  (define rs (series ANCHOR-VERSION-V2 ANCHOR-VERSION-V2))
  (define v (anchor-verify-series rs #:public-key PQ-PUB))
  (check-true (hash-ref v 'ok) (format "~a" (hash-ref v 'problem)))
  (check-true (hash-ref v 'verified) "no classical check is needed for a v2 receipt")
  (check-equal? (hash-ref v 'signed_by) PQ-PUB))

(test-case "a v2 receipt whose ML-DSA-87 signature is wrong fails, whatever its classical one says"
  ;; the forger's case: they can make the weaker signature, not this one
  (define r (car (series ANCHOR-VERSION-V2)))
  (define forged (hash-set r 'pq_signature
                           (bytes->hex (mldsa87-sign (hex->bytes OTHER-PQ)
                                                     (string->bytes/utf-8 (hash-ref r 'payload))))))
  (define v (anchor-verify-series (list forged) #:public-key PQ-PUB))
  (check-false (hash-ref v 'ok))
  (check-true (string-contains? (hash-ref v 'problem) "not signed by the expected key")))

(test-case "a v1 receipt is walked but its signature is never called verified"
  (define rs (series ANCHOR-VERSION-V1 ANCHOR-VERSION-V2 ANCHOR-VERSION))
  (define v (anchor-verify-series rs #:public-key PQ-PUB))
  (check-true (hash-ref v 'ok) (format "~a" (hash-ref v 'problem)))
  (check-equal? (hash-ref v 'legacy_unchecked) '(1))
  (check-false (hash-ref v 'verified) "a series holding a v1 receipt is never `verified`")
  (check-true (hash-ref v 'pq_verified) "but its ML-DSA-87 receipts were checked")
  (check-equal? (hash-ref v 'post_quantum_from) 2)
  (check-true (regexp-match? #rx"openssl" (hash-ref v 'note)) "the note says how to check them")
  ;; ...and the v1 receipt's place in the series still is: an edited payload
  ;; no longer matches the hash the next receipt names
  (define edited (cons (hash-set (car rs) 'payload
                                 (string-replace (hash-ref (car rs) 'payload) "\"o1\"" "\"o9\""))
                       (cdr rs)))
  (check-false (hash-ref (anchor-verify-series edited #:public-key PQ-PUB) 'ok)))

(test-case "a version never moves backwards"
  (for ([vs (list (list ANCHOR-VERSION-V2 ANCHOR-VERSION-V1)
                  (list ANCHOR-VERSION ANCHOR-VERSION-V2)
                  (list ANCHOR-VERSION ANCHOR-VERSION-V1))])
    (define v (anchor-verify-series (apply series vs) #:public-key PQ-PUB))
    (check-false (hash-ref v 'ok) (format "~a" vs))
    (check-equal? (hash-ref v 'broken_at) 2)
    (check-true (string-contains? (hash-ref v 'problem) "older anchor version")))
  ;; forward is the transition, at any step
  (check-true (hash-ref (anchor-verify-series (series ANCHOR-VERSION-V1 ANCHOR-VERSION)
                                              #:public-key PQ-PUB) 'ok)))
