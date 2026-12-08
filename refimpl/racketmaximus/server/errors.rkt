#lang racket/base

;; server/errors.rkt — what a request is allowed to say when it fails (#123).
;;
;; THIS MODULE INSTANTIATES NO CONNECTION POOL, deliberately, and that is the
;; whole reason it exists separately from server/kit.rkt. The rule below was put
;; in kit first, with a comment claiming it was "unit-testable without a live
;; server" — and it was not: requiring kit instantiates the connection POOL,
;; which reads DATABASE_URL at module instantiation. CI's SQLite leg sets that
;; variable to the EMPTY STRING, so the test failed there with
;; `db-connector: unsupported DATABASE_URL` while passing on every machine where
;; the variable happens to be unset or valid. peer.rkt and startup.rkt are free
;; of the domain for exactly this reason; this is the third module to need it.
;;
;; The requires below are modules that take a connection as an ARGUMENT and open
;; none at instantiation, which is the property that matters — the header used to
;; say "no database", which was a stricter claim than the rule and would have
;; forced the SSE classification (#186) back into kit, where it could not be
;; tested.

(provide req-header current-request-id request-id-of server-error-response
         sse-error-event named-fault-status)

(require web-server/http
         web-kit
         (only-in "../domain/db/id.rkt" new-id)
         (only-in "../domain/authz/authz.rkt" exn:fail:forbidden? exn:fail:forbidden-permission)
         (only-in "../surface/messages.rkt" msg-forbidden)
         ;; a model server's failure is named, not a 500 (upstream-fault.rkt)
         (only-in "../domain/tools/faults.rkt" exn:fail:misconfigured?)
         (only-in "../domain/ai/upstream-fault.rkt" exn:fail:upstream?))

;; case-insensitive, and the one place a header is read as a string
(define (req-header req name-bytes)
  (define h (headers-assq* name-bytes (request-headers/raw req)))
  (and h (bytes->string/utf-8 (header-value h))))

;; ---- one request id per request ---------------------------------------------
;; Precedence stated ONCE: a bound id (so `handle` and `with-auth` agree instead
;; of minting two for one request), then an inbound `X-Request-Id` so a proxy's
;; correlation id is the one in every record, then a fresh one.
(define current-request-id (make-parameter #f))
(define (request-id-of req)
  (or (current-request-id)
      (and req (req-header req #"x-request-id"))
      (new-id)))

;; ---- what a 500 may say -----------------------------------------------------
;; `handle` used to answer `(err (exn-message e) 500)`, so EVERY unhandled
;; exception's message became the response body. The duplicate-username INSERT is
;; how that was reported (#123) and SQL is the least of it: #83 r4 sealed four
;; stored `error` columns precisely because this platform's own code quotes what
;; it choked on. That reasoning applies unchanged to a response body, and the
;; wire had never been looked at.
;;
;; TWO OF THE THREE EXAMPLES THIS HEADER USED TO GIVE WERE WRONG, and #186's
;; refusal sweep is what found that out. `domain/tools/jsonschema.rkt` quotes NO
;; value anywhere — every problem string it builds names a path, a constraint and
;; a TYPE — so the `got string "444-55-6666"` this header claimed for it is a
;; message it cannot produce (CLAUDE.md's own copy of that example is correct and
;; was always value-free; the embellishment was local to here, and to the test's
;; fixture, which now says it is invented). And the knowledge-graph extractor
;; does not quote the snippet it refuses either: it names the entity.
;;
;; The real quoting refusals were elsewhere — `compare` in bind.rkt put both
;; whole operands in the message and the renderer put the whole bound value in
;; one — which is the argument for sweeping by enumeration rather than by
;; reputation. Only the surviving example holds: the renderer names the missing
;; placeholder, which is the caller's own template.
;;
;; So the body carries a generic refusal and a REQUEST ID, and the message goes
;; to the log where an operator can find it by that id — which keeps the
;; diagnostic that putting the message in the body was buying.
;;
;; `exn:fail:user?` and `exn:fail:spec?` keep their messages deliberately: those
;; are the caller's own mistake and the detail is the point of refusing rather
;; than ignoring.
(define (server-error-response e rid)
  ;; the operator's copy. stderr, not the body: a container's log is where this
  ;; is read, and the request id is what joins the two.
  (eprintf "ERROR [~a] ~a\n" rid (if (exn? e) (exn-message e) e))
  (json-response (hasheq 'error "internal error"
                         ;; quote this id to an operator and they can find the
                         ;; message; without it a 500 is unactionable
                         'request_id rid)
                 #:code 500))

;; ---- a failure that is not OURS, and says what to change -------------------
;; Reported against 0.17.1: with `TMACH_MODEL_URL` set and `TMACH_MODEL` unset,
;; every chat answered "internal error" while the log said `model 'local' not
;; found`. A model server's refusal is not a fault in this code, and the person
;; who has to fix it is the one reading the response, so it keeps its message:
;;   - `exn:fail:misconfigured` (faults.rkt) — an operator must change a setting:
;;     no such model, no such path, a refused credential, no model configured for
;;     a tool. 503, Service Unavailable, because nothing the CALLER sends will
;;     make it work and it is not their mistake either, which is what 400 says.
;;   - `exn:fail:upstream` (upstream-fault.rkt) — the model server or the
;;     network failed: a 5xx, unreachable, timed out. 502, Bad Gateway, which is
;;     what that status is for.
;; Both messages are composed by this platform from bounded, printable text
;; (`provider-detail`); neither quotes a document. -> status or #f.
(define (named-fault-status e)
  (cond [(exn:fail:misconfigured? e) 503]
        [(exn:fail:upstream? e) 502]
        [else #f]))

;; ---- what an SSE EVENT may say (#186) ---------------------------------------
;; #123 closed the 500-body leak and the streaming path kept it. `sse-response`
;; emitted `(exn-message e)` verbatim, to the client, for every failure — and by
;; then the 200 and its headers have already gone, so there is no status code
;; left to carry the distinction a non-streaming refusal gets from `handle`.
;;
;; Same classification and the same ORDER as `handle`'s: a DELIBERATE refusal
;; keeps its message, because that detail is the point of refusing rather than
;; ignoring, and anything else is generic plus a request id. `exn:fail:user` is a
;; subtype of `exn:fail` and the first matching clause wins, which is why this is
;; a `cond` over predicates in one place rather than a handler list spelled twice
;; (PULL-14's ordering lesson, met in a second file).
;;
;; `exn:fail:spec?` is NOT among them, and that is a measured omission rather
;; than a gap: the only two streaming endpoints are chat and the agent, and a
;; refused workflow spec cannot arise on either. It would be one more clause the
;; day one does.
;;
;; -> (values jsexpr log-message-or-#f). The caller logs, because only it holds
;; the port and the id it is going to emit.
(define (sse-error-event e rid)
  (cond
    [(exn:fail:forbidden? e)
     ;; The same shape as the HTTP refusal: a sentence for the person, the permission
     ;; as its own field for the code.
     (values (hasheq 'error (msg-forbidden) 'permission (exn:fail:forbidden-permission e)) #f)]
    [(exn:fail:user? e) (values (hasheq 'error (exn-message e)) #f)]
    ;; the model server's failure, named — see `named-fault-status`
    [(named-fault-status e) (values (hasheq 'error (exn-message e)) #f)]
    [else
     (values (hasheq 'error "internal error" 'request_id rid)
             (if (exn? e) (exn-message e) (format "~a" e)))]))
