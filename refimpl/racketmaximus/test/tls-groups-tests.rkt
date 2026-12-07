#lang racket/base

;; test/tls-groups-tests.rkt — which key-exchange groups an outbound connection
;; offers is set by OpenSSL's own configuration file, and this is the proof.
;;
;; There is no TMACH_* setting for TLS groups (TLS-9 in docs/design/decisions.md):
;; Racket's `openssl` library has no call for SSL_CTX_set1_groups_list, but it
;; initialises libssl with the default configuration loaded, so a `Groups` line
;; under `system_default` in the file OPENSSL_CONF names governs every context
;; this process makes. docs/ops/configuration.md tells an operator to use that.
;; If a Racket or OpenSSL upgrade ever stops loading the file, that advice would
;; become silently false; this test is what notices.
;;
;; The client runs in a SUBPROCESS because the configuration is read once, when
;; libssl is initialised, so it cannot be changed inside one process.
;;
;;   raco test test/tls-groups-tests.rkt

(require rackunit racket/port racket/file racket/tcp racket/string)

(define OPENSSL (find-executable-path "openssl"))
(define RACKET (find-system-path 'exec-file))

(define (run-quiet . args)
  (define-values (p out in err) (apply subprocess #f #f #f OPENSSL args))
  (close-output-port in)
  (define o (port->string out)) (port->string err)
  (subprocess-wait p)
  o)

(define (has-group? g)
  (and OPENSSL
       (member g (string-split (run-quiet "list" "-tls-groups") #px"[:\\s]+"))
       #t))

(define (free-port)
  (define l (tcp-listen 0 4 #t "127.0.0.1"))
  (define-values (_a port _b _c) (tcp-addresses l #t))
  (tcp-close l)
  port)

(define (wait-listening port)
  (for/or ([_ (in-range 100)])
    (or (with-handlers ([exn:fail? (lambda (_) (sleep 0.05) #f)])
          (define-values (i o) (tcp-connect "127.0.0.1" port))
          (close-input-port i) (close-output-port o) #t))))

;; The client: one handshake with Racket's openssl, reporting the outcome.
(define CLIENT
  (string-append
   "(require openssl)"
   "(with-handlers ([exn:fail? (lambda (e) (display \"REFUSED\"))])"
   "  (define-values (i o) (ssl-connect \"127.0.0.1\" (string->number (vector-ref (current-command-line-arguments) 0)) 'auto))"
   "  (display \"CONNECTED\") (close-output-port o))"))

(define (client port conf)
  (define env (environment-variables-copy (current-environment-variables)))
  (if conf
      (environment-variables-set! env #"OPENSSL_CONF" (string->bytes/utf-8 conf))
      (environment-variables-set! env #"OPENSSL_CONF" #f))
  (parameterize ([current-environment-variables env])
    (define-values (p out in err)
      (subprocess #f #f #f RACKET "-e" CLIENT (number->string port)))
    (close-output-port in)
    (define o (port->string out)) (port->string err)
    (subprocess-wait p)
    o))

(define (groups-conf dir groups)
  (define f (build-path dir (format "groups-~a.cnf" (string-replace groups ":" "-"))))
  (call-with-output-file f #:exists 'replace
    (lambda (o)
      (write-string
       (string-append "openssl_conf = openssl_init\n"
                      "[openssl_init]\nssl_conf = ssl_sect\n"
                      "[ssl_sect]\nsystem_default = system_default_sect\n"
                      "[system_default_sect]\nGroups = " groups "\n")
       o)))
  (path->string f))

(cond
  [(not (has-group? "X25519MLKEM768"))
   (printf "tls-groups-tests: SKIPPED — no openssl on PATH, or it has no X25519MLKEM768\n")]
  [else
   (define dir (make-temporary-file "tmach-tls-groups-~a" 'directory))
   (define cert (path->string (build-path dir "c.pem")))
   (define key (path->string (build-path dir "k.pem")))
   (run-quiet "req" "-x509" "-newkey" "ec" "-pkeyopt" "ec_paramgen_curve:P-256" "-nodes"
              "-keyout" key "-out" cert "-days" "1" "-subj" "/CN=localhost")
   (define port (free-port))
   ;; A server that offers ONLY the hybrid post-quantum group.
   (define-values (srv s-out s-in s-err)
     (subprocess #f #f #f OPENSSL "s_server" "-accept" (number->string port)
                 "-cert" cert "-key" key "-groups" "X25519MLKEM768" "-quiet"))
   (close-output-port s-in)
   (dynamic-wind
     void
     (lambda ()
       (check-true (and (wait-listening port) #t) "the test server came up")
       (test-case "with no configuration the client offers the hybrid group and connects"
         (check-equal? (client port #f) "CONNECTED"))
       (test-case "a Groups line in OPENSSL_CONF restricts what the client offers"
         ;; The control: if the file were ignored this would connect.
         (check-equal? (client port (groups-conf dir "X25519")) "REFUSED"))
       (test-case "a Groups line naming the hybrid group still connects"
         (check-equal? (client port (groups-conf dir "X25519MLKEM768")) "CONNECTED")))
     (lambda ()
       (subprocess-kill srv #t)
       (close-input-port s-out) (close-input-port s-err)
       (delete-directory/files dir #:must-exist? #f)))])
