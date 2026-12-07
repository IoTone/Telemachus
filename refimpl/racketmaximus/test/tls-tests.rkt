#lang racket/base

;; test/tls-tests.rkt — outbound TLS is verified (TLS-1…6).
;;
;; Real TLS servers on ephemeral loopback ports, with certificates made by the
;; `openssl` in the devShell. A box without `openssl` SKIPS AND SAYS SO: a
;; silent skip is how a path goes untested for a year.
;;
;; The control that matters is the first case's: the same server, reached the
;; way every call site reached it before this change, is ACCEPTED. Without it,
;; a refusal could be a broken test server rather than verification working.

(require rackunit racket/file racket/port racket/string racket/system
         racket/list racket/tcp racket/path openssl net/http-client
         sha2-kit
         "../domain/net/tls.rkt"
         (only-in "../domain/agent/llm.rkt" http-post-json))

(define (with-env name value thunk)
  (define saved (getenv name))
  (dynamic-wind (lambda () (putenv name value))
                thunk
                (lambda () (putenv name (or saved "")))))

(define openssl-bin (find-executable-path "openssl"))
(define dir (make-temporary-directory "tmach-tls-~a"))

;; A self-signed certificate whose subjectAltName is `san`. OpenSSL's name
;; check reads subjectAltName, so a CN alone would make every case below fail
;; for a reason that has nothing to do with what it tests.
(define (make-cert! stem san)
  (define key (build-path dir (string-append stem ".key")))
  (define crt (build-path dir (string-append stem ".crt")))
  (unless (parameterize ([current-output-port (open-output-nowhere)]
                         [current-error-port (open-output-nowhere)])
            (system* openssl-bin "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                     "-keyout" (path->string key) "-out" (path->string crt)
                     "-days" "1" "-subj" (string-append "/CN=" stem)
                     "-addext" (string-append "subjectAltName = " san)))
    (error 'tls-tests "openssl could not make a certificate"))
  (values crt key))

;; A server that completes a handshake and answers one HTTP request.
;; -> (values port stop!)
(define (serve! crt key #:protocol [proto 'auto])
  (define ctx (ssl-make-server-context proto))
  (ssl-load-certificate-chain! ctx crt)
  (ssl-load-private-key! ctx key)
  (define l (ssl-listen 0 8 #t "127.0.0.1" ctx))
  (define-values (_a port _b _c) (ssl-addresses l #t))
  (define t
    (thread
     (lambda ()
       (let loop ()
         (with-handlers ([exn:fail? (lambda (_) (void))])
           (define-values (in out) (ssl-accept l))
           (thread
            (lambda ()
              (with-handlers ([exn:fail? (lambda (_) (void))])
                (let drain () (define line (read-line in 'any))
                  (unless (or (eof-object? line) (string=? (string-trim line) "")) (drain)))
                (write-string "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}" out)
                (flush-output out))
              (close-output-port out) (close-input-port in))))
         (loop)))))
  (values port (lambda () (kill-thread t) (ssl-close l))))

(define (handshake host port)
  (define-values (in out) (tls-connect host port))
  (close-output-port out) (close-input-port in) #t)

(define (refusal thunk)
  (with-handlers ([exn:fail? exn-message]) (thunk) #f))

(cond
  [(not openssl-bin)
   (printf "tls-tests: SKIPPED — no openssl on PATH, so verification was not exercised\n")]
  [else
   (define-values (good-crt good-key) (make-cert! "loopback" "IP:127.0.0.1"))
   (define-values (evil-crt evil-key) (make-cert! "evil.example" "DNS:evil.example"))

   (test-case "a self-signed certificate is refused; the old way accepted it (control)"
     (define-values (port stop!) (serve! evil-crt evil-key))
     (dynamic-wind void
       (lambda ()
         ;; THE CONTROL: how fetch.rkt and s3/client.rkt connected before.
         (check-true (let-values ([(i o) (ssl-connect "127.0.0.1" port 'auto)])
                       (close-output-port o) (close-input-port i) #t)
                     "the unverified context must accept this server, or the test proves nothing")
         (define m (refusal (lambda () (handshake "127.0.0.1" port))))
         (check-true (string? m) "the verifying context must refuse it")
         (check-true (string-contains? m "TMACH_TLS_CA_BUNDLE")
                     "the refusal names the remedy")
         (check-true (tls-certificate-failure? m)))
       stop!))

   (test-case "a private CA in TMACH_TLS_CA_BUNDLE is trusted"
     (define-values (port stop!) (serve! good-crt good-key))
     (dynamic-wind void
       (lambda ()
         (check-true (string? (refusal (lambda () (handshake "127.0.0.1" port))))
                     "without the bundle the certificate is unknown")
         (with-env "TMACH_TLS_CA_BUNDLE" (path->string good-crt)
           (lambda () (check-true (handshake "127.0.0.1" port)))))
       stop!))

   (test-case "a trusted certificate for ANOTHER name is refused (the name is checked)"
     ;; evil.example's certificate is trusted here; the connection is to
     ;; 127.0.0.1, which it does not name. A chain-only check would accept it.
     (define-values (port stop!) (serve! evil-crt evil-key))
     (dynamic-wind void
       (lambda ()
         (with-env "TMACH_TLS_CA_BUNDLE" (path->string evil-crt)
           (lambda ()
             (check-true (string? (refusal (lambda () (handshake "127.0.0.1" port))))))))
       stop!))

   (test-case "a bundle that is named and missing is a refusal, not a fallback"
     (with-env "TMACH_TLS_CA_BUNDLE" (path->string (build-path dir "nope.pem"))
       (lambda ()
         (check-true (string-contains? (or (refusal tls-client-context) "") "not there")))))

   (test-case "TMACH_TLS_MIN_VERSION=1.3 refuses a TLS 1.2-only server; 1.2 accepts it"
     (define-values (port stop!) (serve! good-crt good-key #:protocol 'tls12))
     (dynamic-wind void
       (lambda ()
         (with-env "TMACH_TLS_CA_BUNDLE" (path->string good-crt)
           (lambda ()
             (check-true (handshake "127.0.0.1" port) "the default floor is 1.2")
             (with-env "TMACH_TLS_MIN_VERSION" "1.3"
               (lambda ()
                 (check-true (string? (refusal (lambda () (handshake "127.0.0.1" port)))))
                 (check-equal? (hash-ref (tls-posture) 'min_version) "1.3"))))))
       stop!))

   (test-case "an unreadable TMACH_TLS_MIN_VERSION is refused, never read as 1.2"
     (with-env "TMACH_TLS_MIN_VERSION" "1.0"
       (lambda () (check-true (string? (refusal tls-client-context))))))

   (test-case "the model client goes through it too, and does not retry a certificate"
     (define-values (port stop!) (serve! evil-crt evil-key))
     (dynamic-wind void
       (lambda ()
         (define m (refusal (lambda ()
                              (http-post-json (format "https://127.0.0.1:~a/v1/chat/completions" port)
                                              (hasheq 'model "x") '() #:timeout 10 #:retries 3))))
         (check-true (and m (string-contains? m "did not verify")) (format "got: ~a" m)))
       stop!))])

;; ---- no call site may open an unverified connection again ----------------------
;; A source scan, comment lines stripped, over every module that can reach the
;; network. The SMTP transport is the one exception and it is a recorded
;; decision (MAIL-26): its verification is an operator switch.
(test-case "no unverified TLS connection anywhere outside the SMTP transport"
  (define here (path-only (path->complete-path (syntax-source #'here))))
  (define root (simplify-path (build-path here 'up)))
  (define bad
    (for*/list ([sub '("domain" "server" "cli" "plugins" "pkgs")]
                [f (in-directory (build-path root sub))]
                #:when (regexp-match? #rx"[.]rkt$" (path->string f))
                #:unless (regexp-match? #rx"/compiled/|mail/transport[.]rkt$|net/tls[.]rkt$" (path->string f))
                [line (in-list (file->lines f))]
                #:unless (regexp-match? #px"^\\s*;" line)
                #:when (regexp-match? #px"ssl-connect[^()]*'auto|#:ssl\\?\\s+(ssl\\?|#t)\\b|ssl-make-client-context" line))
      (format "~a: ~a" (find-relative-path root f) (string-trim line))))
  (check-equal? bad '()))

;; ---- the verifying port --------------------------------------------------------
(test-case "sha256-verifying-port passes the bytes through and checks them at the end"
  (define data (make-bytes 700000 65))
  (define good (sha256-hex data))
  (define out (port->bytes (sha256-verifying-port (open-input-bytes data) good)))
  (check-equal? out data)
  (define bad (make-string 64 #\0))
  (check-exn #rx"do not match their digest"
             (lambda () (port->bytes (sha256-verifying-port (open-input-bytes data) bad))))
  ;; closing early is not a verdict, and does not raise
  (define p (sha256-verifying-port (open-input-bytes data) bad))
  (read-bytes 10 p)
  (check-not-exn (lambda () (close-input-port p))))
