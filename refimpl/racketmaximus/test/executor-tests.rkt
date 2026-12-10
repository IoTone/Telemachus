#lang racket/base

;; test/executor-tests.rkt — slice 7: the local-model executor (fallback + parsing).
;; The real HTTP path needs a running model; here we pin the fallback and the pure
;; response parser.  raco test test/executor-tests.rkt

(require rackunit "../domain/ai/executor.rkt")

(test-case "executor: simulated fallback when no model configured"
  (check-false (model-configured?))                     ; TMACH_MODEL_URL unset in tests
  (define-values (reply tokens) (run-chat "hello world"))
  (check-equal? reply "HELLO WORLD")
  (check-true (> tokens 0)))

(test-case "executor: parse OpenAI-compatible response (reply + usage tokens)"
  (define resp (hasheq 'choices (list (hasheq 'message (hasheq 'role "assistant" 'content "Hi there")))
                       'usage (hasheq 'total_tokens 42)))
  (define-values (reply tokens) (parse-chat-response resp))
  (check-equal? reply "Hi there")
  (check-equal? tokens 42))

(test-case "executor: parse tolerates missing usage / empty choices"
  (define-values (r1 t1) (parse-chat-response (hasheq 'choices (list (hasheq 'message (hasheq 'content "x"))))))
  (check-equal? r1 "x")
  (check-false t1)
  (define-values (r2 t2) (parse-chat-response (hasheq)))
  (check-equal? r2 "")
  (check-false t2))

(test-case "executor: token estimate"
  (check-equal? (estimate-tokens "12345678") 2)
  (check-true (>= (estimate-tokens "") 1)))

(test-case "executor: chat-result carries the provider's finish reason"
  ;; A reply the model's output ceiling stopped parses exactly like a complete one, so a consumer of
  ;; the stored job result can tell them apart only by what the provider said (2026-12-09: an
  ;; extraction cut at the ceiling was stored and settled as a complete read).
  (define (resp reason)
    (hasheq 'choices (list (hasheq 'message (hasheq 'content "x") 'finish_reason reason))
            'usage (hasheq 'total_tokens 7)))
  (check-equal? (hash-ref (chat-result (resp "length")) 'finish_reason) "length")
  (check-equal? (hash-ref (chat-result (resp "stop")) 'finish_reason) "stop")
  (check-equal? (hash-ref (chat-result (resp "length")) 'reply) "x")
  (check-equal? (hash-ref (chat-result (resp "length")) 'tokens_used) 7))

(test-case "executor: chat-result reads a provider that spells it stop_reason"
  (define r (chat-result (hasheq 'choices (list (hasheq 'message (hasheq 'content "x")
                                                       'stop_reason "max_tokens")))))
  (check-equal? (hash-ref r 'finish_reason) "max_tokens"))

(test-case "executor: chat-result reports the absence of a reason as #f"
  ;; #f rather than a guess at "stop". A caller that treated an invented "stop" as clean would be
  ;; trusting a value this code made up, which is worse than being told nothing.
  (check-false (hash-ref (chat-result (hasheq)) 'finish_reason #f))
  (check-false (hash-ref (chat-result (hasheq 'choices (list (hasheq 'message (hasheq 'content "x")))))
                         'finish_reason #f))
  ;; the key is absent, so a reader asks with a default rather than finding a false that reads like a value
  (check-false (hash-has-key? (chat-result (hasheq)) 'finish_reason))
  ;; a reason that is not a string is not a reason
  (check-false (hash-ref (chat-result (hasheq 'choices (list (hasheq 'message (hasheq 'content "x")
                                                                   'finish_reason 5))))
                         'finish_reason #f)))

(test-case "executor: chat-result keeps the reply and token behaviour the worker had"
  (define r (chat-result (hasheq 'choices (list (hasheq 'message
                                                        (hasheq 'content (list (hasheq 'type "text" 'text "a")
                                                                               (hasheq 'type "text" 'text "b")))))
                                  'usage (hasheq 'total_tokens 9))))
  (check-equal? (hash-ref r 'reply) "ab")
  (check-equal? (hash-ref r 'tokens_used) 9)
  ;; no usage: the character estimate, as the worker always did
  (check-equal? (hash-ref (chat-result (hasheq 'choices (list (hasheq 'message (hasheq 'content "12345678")))))
                          'tokens_used)
                2)
  ;; a reply that carries parts and no text is refused by name, and as the worker's own error
  (check-exn #rx"could not be read as text"
             (lambda ()
               (chat-result (hasheq 'choices (list (hasheq 'message
                                                           (hasheq 'content (list (hasheq 'type "image_url"
                                                                                          'image_url (hasheq 'url "http://x")))))))
                            'worker))))
