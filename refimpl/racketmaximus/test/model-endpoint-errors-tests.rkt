#lang racket/base

;; test/model-endpoint-errors-tests.rkt — a model server's failure is named,
;; and it is not a 500.
;;
;; Reported against 0.17.1: with `TMACH_MODEL_URL` pointing at a running ollama
;; and `TMACH_MODEL` unset, every chat answered `{"error":"internal error"}`
;; with a 500, while the log said `model 'local' not found`. The model seams
;; raised the server's refusal with a bare `error`, and #123 correctly hides an
;; unclassified exception's message, so the one sentence that said what to do
;; reached stderr and nobody else.
;;
;; The composer is exercised directly (every model seam needs a live socket),
;; and two cases drive real sockets through `model-exchange`, because the second
;; defect — a plain-text "405 method not allowed" parsing as the JSON NUMBER 405
;; and becoming a contract violation, i.e. a 500 again — lived in the transport
;; and no composer test could have seen it.
;;
;; Ports are taken from the kernel, not fixed.   raco test test/model-endpoint-errors-tests.rkt

(require rackunit
         racket/tcp
         racket/string
         (only-in "../domain/ai/executor.rkt"
                  raise-endpoint-http seam-for provider-detail model-exchange)
         (only-in "../domain/tools/faults.rkt" exn:fail:misconfigured?)
         "../domain/ai/upstream-fault.rkt"
         (only-in "../server/errors.rkt" named-fault-status sse-error-event))

;; The variable NAME is passed as a value (ENVN-2's gate), and "" is absent
;; under `tmach-env`, so restoring to "" unsets.
(define (with-env name value thunk)
  (define saved (getenv name))
  (dynamic-wind (lambda () (putenv name value))
                thunk
                (lambda () (putenv name (or saved "")))))

(define (caught thunk)
  (with-handlers ([exn:fail? values]) (thunk) #f))

(define (refusal code detail mdl #:what [what "model"] #:executor [ex #f])
  (caught (lambda () (raise-endpoint-http 'run-chat (seam-for what) code detail mdl #:executor ex))))

;; ---- 1. the reported case ------------------------------------------------------
(test-case "no model named: the placeholder was sent, and the message says so"
  (with-env "TMACH_MODEL" ""
    (lambda ()
      (define e (refusal 404 "model 'local' not found" "local"))
      (check-true (exn:fail:misconfigured? e) "an operator must change a setting")
      (define m (exn-message e))
      ;; test/pull-smoke.sh asserts this prefix on a failed job; keep it
      (check-true (string-contains? m "model endpoint returned HTTP 404: model 'local' not found"))
      (check-true (string-contains? m "TMACH_MODEL is not set"))
      (check-true (string-contains? m "ollama list")))))

(test-case "a model named that the server does not have"
  (with-env "TMACH_MODEL" "qwen2.5:7b"
    (lambda ()
      (define m (exn-message (refusal 404 "model 'qwen2.5:7b' not found" "qwen2.5:7b")))
      (check-true (string-contains? m "no model named \"qwen2.5:7b\""))
      (check-true (string-contains? m "set TMACH_MODEL"))
      (check-false (string-contains? m "is not set")
                   "the variable IS set, and saying otherwise sends the reader to the wrong fix"))))

;; ---- 2. the other ways the setting is wrong -------------------------------------
(test-case "a 404 that does not mention a model is a wrong path"
  (define m (exn-message (refusal 404 "404 page not found" "m")))
  (check-true (string-contains? m "TMACH_MODEL_URL must be the full URL"))
  (check-true (string-contains? m "/v1/chat/completions")))

(test-case "a 405 is the base URL, the commonest wrong path"
  (define e (refusal 405 "405 method not allowed" "m"))
  (check-true (exn:fail:misconfigured? e))
  (check-true (string-contains? (exn-message e) "must be the full URL")))

(test-case "a refused credential names the key variable"
  (for ([code '(401 403)])
    (define e (refusal code "invalid_api_key" "m"))
    (check-true (exn:fail:misconfigured? e))
    (check-true (string-contains? (exn-message e) "TMACH_MODEL_KEY"))))

(test-case "each seam names its OWN variables"
  (with-env "TMACH_EMBED_MODEL" ""
    (lambda ()
      (define m (exn-message (refusal 404 "model 'local-embed' not found" "local-embed"
                                      #:what "embedding")))
      (check-true (string-contains? m "embedding endpoint returned HTTP 404"))
      (check-true (string-contains? m "TMACH_EMBED_MODEL is not set"))))
  (define m (exn-message (refusal 404 "not found" "w" #:what "transcription")))
  (check-true (string-contains? m "TMACH_TRANSCRIBE_URL"))
  (check-true (string-contains? m "/v1/audio/transcriptions")))

(test-case "a named executor's advice names the executor, not the environment"
  (define m (exn-message (refusal 404 "model 'x' not found" "x" #:executor "gpu-a")))
  (check-true (string-contains? m "executor gpu-a"))
  (check-false (string-contains? m "TMACH_MODEL")
               "the executor's model lives on its row, so the variable is the wrong lever"))

;; ---- 3. the server failed: not a setting ---------------------------------------
(test-case "a 5xx is the server's failure, carries its status, and is NOT a misconfiguration"
  (define e (refusal 500 "boom" "m"))
  (check-true (exn:fail:upstream? e))
  (check-false (exn:fail:misconfigured? e)
               "a fan-out records this against one item and carries on (WF-14)")
  (check-equal? (exn:fail:upstream-status e) 500))

;; ---- 4. what the HTTP layer answers ---------------------------------------------
(test-case "503 for a setting, 502 for the server, nothing for anything else"
  (check-equal? (named-fault-status (refusal 404 "model 'm' not found" "m")) 503)
  (check-equal? (named-fault-status (refusal 502 "bad gateway" "m")) 502)
  (check-false (named-fault-status (exn:fail "a bug" (current-continuation-marks)))
               "an internal fault stays an internal fault (#123)")
  (check-false (named-fault-status (exn:fail:user "caller" (current-continuation-marks)))))

(test-case "a stream event keeps the message, where an internal fault does not"
  (define-values (ev log) (sse-error-event (refusal 404 "model 'm' not found" "m") "rid"))
  (check-true (string-contains? (hash-ref ev 'error) "model 'm' not found"))
  (check-false log "nothing to hide, so nothing goes to stderr instead")
  (define-values (ev2 log2) (sse-error-event (exn:fail "a bug" (current-continuation-marks)) "rid"))
  (check-equal? (hash-ref ev2 'error) "internal error"))

(test-case "the OpenAI error OBJECT contributes its message, not a printed hash"
  (check-equal? (provider-detail (hasheq 'error (hasheq 'message "model 'local' not found"
                                                        'type "not_found_error" 'code 'null)))
                "model 'local' not found")
  (check-equal? (provider-detail (hasheq 'error "plain")) "plain"))

;; ---- 5. real sockets, through `model-exchange` ----------------------------------
;; One connection, one canned answer, then close.
;; A PORT THIS TEST NEEDS IS NOT A PORT THIS TEST OWNS. The two below were fixed numbers, grepped
;; free when they were written, and a second project running on the same machine takes them: found
;; 2026-12-07 with the ops-hero dev stack holding 8971 and 8972, which turned "nothing listening" into
;; a 404 from somebody else's server and failed a test about this platform's error handling. A free
;; port is asked for instead, and the one that is found is used.
(define (free-port)
  ;; A candidate that binds is a port nothing else holds. `(tcp-listen 0 ...)` would be the obvious
  ;; way to ask, but `tcp-addresses` on a listener reports the address it was given rather than the
  ;; one the kernel chose, so the number comes back as 0.
  (let loop ([tries 50])
    (define candidate (+ 20000 (random 20000)))
    (with-handlers ([exn:fail?
                     (lambda (e)
                       (if (> tries 1) (loop (sub1 tries)) (raise e)))])
      (tcp-close (tcp-listen candidate 4 #t "127.0.0.1"))
      candidate)))

(define (serve-once! port status content-type body)
  (define l (tcp-listen port 4 #t "127.0.0.1"))
  (define t
    (thread (lambda ()
              (let loop ()
                (define-values (in out) (tcp-accept l))
                (with-handlers ([exn:fail? void])
                  (let read-headers ([len 0])
                    (define line (read-line in 'any))
                    (cond [(or (eof-object? line) (string=? line ""))
                           (when (> len 0) (read-bytes len in))]
                          [(regexp-match #px"(?i:^content-length:[ ]*([0-9]+))" line)
                           => (lambda (m) (read-headers (string->number (cadr m))))]
                          [else (read-headers len)]))
                  (define b (string->bytes/utf-8 body))
                  (fprintf out "HTTP/1.1 ~a X\r\nContent-Type: ~a\r\nContent-Length: ~a\r\nConnection: close\r\n\r\n"
                           status content-type (bytes-length b))
                  (write-bytes b out)
                  (close-output-port out))
                (loop)))))
  (lambda () (kill-thread t) (tcp-close l)))

(define (exchange-against port)
  (with-env "TMACH_MODEL_URL" (format "http://127.0.0.1:~a/" port)
    (lambda ()
      (with-env "TMACH_MODEL_RETRIES" "0"
        (lambda ()
          (caught (lambda ()
                    (model-exchange (list (hasheq 'role "user" 'content "hi")) #:who 'run-chat))))))))

(test-case "a plain-text 405 is named, and is no longer a contract violation"
  (define port (free-port))
  (define stop! (serve-once! port 405 "text/plain" "405 method not allowed"))
  (define e (dynamic-wind void (lambda () (exchange-against port)) stop!))
  (check-true (exn:fail:misconfigured? e)
              (format "expected the named refusal, got: ~a" (and e (exn-message e))))
  (check-true (string-contains? (exn-message e) "405 method not allowed")))

(test-case "nothing listening is the server's failure, with no status"
  ;; a port that was free a moment ago and that nothing is listening on
  (define e (exchange-against (free-port)))
  (check-true (exn:fail:upstream? e) (format "got: ~a" (and e (exn-message e))))
  (check-false (exn:fail:upstream-status e))
  (check-true (string-contains? (exn-message e) "Check TMACH_MODEL_URL"))
  (check-false (regexp-match? #rx"\n" (exn-message e))
               "a socket error's own layout is flattened to one line"))
