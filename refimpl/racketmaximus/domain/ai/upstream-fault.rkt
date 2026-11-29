#lang racket/base

;; upstream-fault.rkt — a model server failed, and the failure is NOT ours.
;;
;; Reported from outside against 0.17.1: with `TMACH_MODEL_URL` pointing at a
;; running ollama and `TMACH_MODEL` unset, every chat answered
;; `{"error":"internal error"}` with a 500. The model server had answered, quite
;; clearly, `model 'local' not found` — the placeholder name this instance sends
;; when no model is named — and that sentence reached stderr and nobody else,
;; because the model seams raised it with a bare `error` and #123 rightly turns
;; every unclassified exception into a generic 500. The classification was the
;; gap, not the leak rule.
;;
;; TWO KINDS, BECAUSE THE REMEDIES DIFFER.
;;   - A refusal that says the CONFIGURATION is wrong (no such model, no such
;;     path, a refused credential) is `exn:fail:misconfigured` from faults.rkt,
;;     so a workflow fan-out stops at its first child (WF-14) rather than
;;     failing every item with the same sentence, and the HTTP layer answers 503.
;;   - Anything else the model server or the network did — a 5xx, a refused
;;     connection, a timeout — is this struct, which the HTTP layer answers as a
;;     502. It is the next attempt's business, not an operator's, so a fan-out
;;     records it against the one item and carries on.
;;
;; THE MESSAGE IS ALLOWED TO REACH THE CALLER. #123 keeps an exception's text off
;; the wire because this platform's own code quotes what it choked on. A model
;; server's error string is bounded and made printable before it gets here
;; (`provider-detail`, SEC-8/SEC-12), and it describes the server, not a document.
;;
;; No dependencies, for faults.rkt's reason: the model client raises it and the
;; HTTP layer catches it, and neither should have to require the other.

(provide (struct-out exn:fail:upstream) raise-upstream)

;; `status` is the HTTP status the model server answered, or #f for a failure
;; that never got one (unreachable, timed out).
(struct exn:fail:upstream exn:fail (status) #:transparent)

(define (raise-upstream who status message)
  (raise (exn:fail:upstream (if who (format "~a: ~a" who message) message)
                            (current-continuation-marks)
                            status)))
