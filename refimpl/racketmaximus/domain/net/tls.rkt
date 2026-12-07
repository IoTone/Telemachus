#lang racket/base

;; domain/net/tls.rkt — the ONE client TLS context every outbound HTTPS request
;; uses (TLS-1…6 in docs/design/decisions.md).
;;
;; WHY THIS EXISTS. Every outbound HTTPS path opened its connection with
;; `(ssl-connect host port 'auto)` or `(http-conn-open host #:ssl? #t)`. In
;; Racket's binding both make a client context with VERIFICATION OFF: no chain
;; check and no hostname check. Measured, not assumed — a local server
;; presenting a self-signed certificate for another name completed the
;; handshake through both, and only a verifying context refused it. So a
;; machine on the network path could read and rewrite model API keys, worker
;; tokens, feed credentials, webhook deliveries and every document sent to an
;; S3 blob store, while every policy that assumes HTTPS reported itself intact.
;;
;; WHAT VERIFICATION MEANS HERE is MAIL-30's answer: the chain AND the name.
;; A verified chain with no name check accepts any certificate a public CA ever
;; issued, for any host, which against the active attacker this is about buys
;; nearly nothing. The name is the one the caller connects to, never anything
;; the far end says about itself.
;;
;; THERE IS NO SWITCH TO TURN IT OFF (TLS-2). A private endpoint with its own
;; CA is the case an off switch would be for, and the answer to it is the CA
;; bundle below: it verifies against that CA and keeps verifying the public
;; endpoints beside it. An off switch would be one environment variable away
;; from undoing this file on every connection at once.
;;
;; SMTP keeps its own builder (`domain/mail/transport.rkt`, MAIL-26…31): there
;; verification is an operator-visible switch that defaults off, by a recorded
;; decision about self-signed internal relays, and its bundle variable is its
;; own. This module does not change that posture.

(require racket/string
         openssl
         "../../config.rkt")

(provide tls-client-context
         tls-connect
         tls-ca-bundle
         tls-min-version
         tls-certificate-failure?
         tls-refusal-message
         tls-posture)

;; ---- configuration ----------------------------------------------------------

;; An extra trust source, loaded IN ADDITION to the host's defaults (MAIL-29's
;; rule): an operator with a private CA gets verification against it and keeps
;; it for public endpoints too. `SSL_CERT_FILE` is honoured as a fallback, as
;; the mail transport does, because it is the variable the rest of the world
;; sets and the one the container image already sets.
(define (tls-ca-bundle)
  (define v (or (tmach-env "TLS_CA_BUNDLE") (getenv "SSL_CERT_FILE")))
  (and (string? v) (not (string=? (string-trim v) "")) (string-trim v)))

;; "1.2" (the default) or "1.3". NSA's PP-26-4956 asks for TLS 1.3 where
;; possible and TLS 1.2 only where it is not, so a deployment that knows every
;; endpoint it calls speaks 1.3 can say so. Anything else is refused at the
;; first connection rather than silently read as 1.2: a typo in a security
;; setting must not quietly leave it weaker than asked.
(define (tls-min-version)
  (define v (tmach-env "TLS_MIN_VERSION"))
  (cond [(or (not v) (string=? (string-trim v) "")) "1.2"]
        [(member (string-trim v) '("1.2" "1.3")) (string-trim v)]
        [else (raise-user-error
               (format "TMACH_TLS_MIN_VERSION must be 1.2 or 1.3, not ~s" v))]))

;; ---- the context ------------------------------------------------------------

;; Built once per (bundle, minimum) and reused: loading the host's trust store
;; (the keychain on macOS) costs milliseconds, and an SSL_CTX is safe to share
;; across connections. Keyed on the settings so a test, or a process handed a
;; new environment, gets a context that matches what it is now configured to do.
(define cache (make-hash))
(define cache-lock (make-semaphore 1))

(define (build bundle min)
  (define ctx (ssl-make-client-context (if (equal? min "1.3") 'tls13 'auto)))
  (ssl-load-default-verify-sources! ctx)
  (when bundle
    ;; A bundle an operator NAMED and that is not there is a refusal, never a
    ;; fall back to the defaults: that would verify against a different trust
    ;; store than the one they configured and report success.
    (unless (file-exists? bundle)
      (raise-user-error
       (format "TMACH_TLS_CA_BUNDLE (or SSL_CERT_FILE) names a file that is not there: ~a" bundle)))
    (ssl-load-verify-source! ctx bundle))
  (ssl-set-verify! ctx #t)
  (ssl-set-verify-hostname! ctx #t)
  (ssl-seal-context! ctx)
  ctx)

(define (tls-client-context)
  (define bundle (tls-ca-bundle))
  (define min (tls-min-version))
  (define key (cons bundle min))
  (call-with-semaphore cache-lock
    (lambda ()
      (or (hash-ref cache key #f)
          (let ([ctx (build bundle min)]) (hash-set! cache key ctx) ctx)))))

;; ---- connecting -------------------------------------------------------------

;; Read off the message, as the mail transport does, because `ssl-connect`
;; raises a plain exn:fail with no structured status. Deliberately narrow: an
;; ordinary refused connection must not be reported as a trust problem.
(define (tls-certificate-failure? m)
  (and (string? m)
       (regexp-match? #px"(?i:certificate|verify failed|hostname mismatch|unable to get local issuer|self.signed)" m)
       #t))

;; A certificate refusal is re-raised naming the remedy. openssl's own text is
;; the same for an untrusted issuer and a wrong name and says nothing about the
;; knob, so an operator who has just upgraded would read it as the endpoint
;; having broken. The original detail is kept after ours.
(define (tls-refusal-message host detail)
  (format (string-append
           "the TLS certificate of ~a did not verify, so nothing was sent. "
           "If it is issued by a private CA, add that CA to the file named by "
           "TMACH_TLS_CA_BUNDLE. Detail: ~a")
          host detail))

(define (explain host e)
  (if (tls-certificate-failure? (exn-message e))
      (raise (make-exn:fail:network (tls-refusal-message host (exn-message e))
                                    (exn-continuation-marks e)))
      (raise e)))

;; `ssl-connect` with the verifying context. The first argument is the name
;; verification checks; callers pass the host they were asked to reach.
(define (tls-connect host port)
  (with-handlers ([exn:fail? (lambda (e) (explain host e))])
    (ssl-connect host port (tls-client-context))))

;; For GET /api/admin/status and the boot line: what outbound TLS does on this
;; instance. Never the bundle's contents; its path is operator configuration.
(define (tls-posture)
  (hasheq 'verify #t
          'min_version (with-handlers ([exn:fail? (lambda (_) "invalid")]) (tls-min-version))
          'ca_bundle (or (tls-ca-bundle) 'null)))
