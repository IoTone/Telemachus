#lang racket/base

;; domain/mcp/client.rkt — a minimal Model Context Protocol client with two
;; transports behind one interface:
;;   • stdio          — subprocess, newline-delimited JSON-RPC 2.0
;;   • Streamable HTTP — POST JSON-RPC to a URL; response is application/json or
;;                       an SSE stream; Mcp-Session-Id header is echoed back.
;;
;; A connection is (rpc notify close): request/response, fire-and-forget notify,
;; teardown. Calls on one connection are serialized so concurrent agent requests
;; don't interleave.
;;
;; Every exchange has a deadline and runs in its own thread, under the custodian
;; that made the connection. The caller is often a web request, whose custodian is
;; shut down with it: work done directly in the request could leave the lock held
;; for ever, or a reconnected server with closed ports.

(require (only-in "../net/remote-detail.rkt" remote-detail)
         (only-in "../net/tls.rkt" tls-client-context tls-certificate-failure? tls-refusal-message))

(require (only-in "../../config.rkt" impl-root app-version) json
         racket/string
         racket/port
         racket/system
         net/url
         net/http-client)

(provide (struct-out mcp-conn) (struct-out exn:fail:mcp-gone)
         STDIO-ENV MCP-CALL-SECONDS
         mcp-connect mcp-connect-stdio mcp-connect-http
         mcp-close mcp-list-tools mcp-call-tool
         mcp-client-version)

;; What this client announces in the initialize handshake: the build's own
;; version, from `config.rkt`'s `app-version`, which reads VERSION at RUN time so
;; `raco make` cannot leave a stale number baked into the .zo.
;;
;; This was a literal `"0.6.0"` and then a literal `"0.7.0"`, and both were wrong
;; within one release of being written — main had moved to 0.8.1 while the
;; handshake still announced 0.7.0, so every MCP server that logged the client
;; version recorded a build nobody was running. A second spelling of the version
;; is the defect, not the number in it. `test/mcp-tests.rkt` still pins the
;; handshake to VERSION, so a future refactor cannot quietly detach it.
(define mcp-client-version app-version)

;; rpc    : (request-obj id secs) -> response-obj (the one whose id matches)
;; notify : (notif-obj) -> void
; alive?  : () -> boolean; a local program can exit, an HTTP server is asked each time
(struct mcp-conn (rpc notify close lock id-box custodian alive?) #:transparent)

;; The connection has ended and this request was NOT acted on, so a caller may
;; reconnect and send it again. A request that may have been acted on raises a
;; plain exn:fail instead: a tool can have side effects, so it is not repeated.
(struct exn:fail:mcp-gone exn:fail () #:transparent)
(define (gone! fmt . args)
  (raise (exn:fail:mcp-gone (string-append "mcp: " (apply format fmt args)) (current-continuation-marks))))

(define MCP-CALL-SECONDS 60)          ; a tool call; `timeout` in the config changes it
(define MCP-MAX-REPLY (* 8 1024 1024))

;; Run `thunk` in a thread owned by `cust`, for at most `secs`. `on-timeout` runs
;; first when the time is up, and closes whatever the thread is blocked on.
(define (run-owned cust secs thunk on-timeout)
  (define result (box #f))
  (define t
    (parameterize ([current-custodian cust])
      (thread (lambda ()
                (set-box! result (with-handlers ([exn:fail? values]) (list (thunk))))))))
  (unless (sync/timeout secs t)
    (on-timeout)
    (kill-thread t)
    (error 'mcp "the server did not answer within ~a seconds" secs))
  (define r (unbox result))
  (cond [(pair? r) (car r)]
        [(exn? r) (raise r)]
        [else (error 'mcp "the connection was closed")]))

;; Values this server was given in confidence, taken out of anything it says back
;; before that reaches a log, a model or a person.
(define (redact s secrets)
  (for/fold ([s s]) ([x (in-list secrets)] #:when (>= (string-length x) 4))
    (string-replace s x "[hidden]")))

(define (parse-json s) (with-handlers ([exn:fail? (lambda (_) #f)]) (string->jsexpr s)))

;; ---- transport-agnostic request/notify + handshake --------------------------
;; The lock is taken inside the owned thread, so a caller that goes away cannot
;; leave it held.
(define (locked c thunk secs)
  (when (custodian-shut-down? (mcp-conn-custodian c)) (gone! "the connection is closed"))
  (run-owned (mcp-conn-custodian c) (+ 15 (* 2 secs))
             (lambda ()
               (unless (sync/timeout secs (mcp-conn-lock c))
                 (error 'mcp "the server is still busy with another call"))
               (dynamic-wind void thunk (lambda () (semaphore-post (mcp-conn-lock c)))))
             void))

(define (request c method params [secs 20])
  (locked c
    (lambda ()
      (define id (add1 (unbox (mcp-conn-id-box c))))
      (set-box! (mcp-conn-id-box c) id)
      (define resp ((mcp-conn-rpc c) (hasheq 'jsonrpc "2.0" 'id id 'method method 'params params) id secs))
      (cond
        [(not (hash? resp)) (error 'mcp "no/invalid response from ~a" method)]
        ;; SEC-12: a remote MCP server's own words, bounded and made printable.
        ;; This is the asker SEC-8 found outside `provider-detail` and recorded
        ;; as a refactor; the refactor turned up that `provider-detail` itself
        ;; was missing the control-character half, so all four askers share both
        ;; halves now. `error.message` rather than `error` because the field path
        ;; is JSON-RPC's business and the bound is not.
        [(hash-has-key? resp 'error) (error 'mcp "~a" (rpc-error-detail resp))]
        [else (hash-ref resp 'result (hasheq))]))
    secs))

(define (rpc-error-detail resp)
  (remote-detail (let ([e (hash-ref resp 'error)])
                   (and (hash? e) (hash-ref e 'message #f)))
                 #:absent "the server refused and said nothing"))

(define (notify c method params secs)
  (locked c
    (lambda () ((mcp-conn-notify c) (hasheq 'jsonrpc "2.0" 'method method 'params params) secs))
    secs))

(define (handshake c secs)
  (with-handlers ([exn:fail? (lambda (e) (mcp-close c) (raise e))])
    (request c "initialize"
             (hasheq 'protocolVersion "2024-11-05" 'capabilities (hasheq)
                     'clientInfo (hasheq 'name "telemachus" 'version mcp-client-version))
             secs)
    (notify c "notifications/initialized" (hasheq) secs)))

;; ---- stdio transport --------------------------------------------------------
(define (resolve-cmd command)
  (cond [(absolute-path? command) command]
        [(find-executable-path command) => values]
        [else (error 'mcp "no program called ~a on PATH" command)]))

;; A config's relative script path (e.g. "test/mock-mcp.rkt") means "relative to the
;; implementation", not "relative to wherever the server happened to be started" —
;; which was already broken when running from another directory, and is guaranteed
;; broken for a packaged install whose CWD is arbitrary.
(define (resolve-arg a)
  (if (and (string? a) (regexp-match #rx"[.]rkt$" a) (not (absolute-path? a))
           (file-exists? (build-path impl-root a)))
      (path->string (build-path impl-root a))
      a))

;; THE ENVIRONMENT A LOCAL SERVER GETS. It used to inherit all of TMach's, which
;; holds the secret key, the token pepper and the database password, and this is
;; somebody else's program. So it is a list of what a program needs to run at
;; all; anything more is named in the config, by `env` or `env_from`.
(define STDIO-ENV
  '("PATH" "HOME" "USER" "LOGNAME" "SHELL" "TERM" "LANG" "LC_ALL" "LC_CTYPE" "TZ" "TZDIR"
    "TMPDIR" "TMP" "TEMP" "SSL_CERT_FILE" "NIX_SSL_CERT_FILE" "NODE_EXTRA_CA_CERTS"
    "PLTCOLLECTS"))

(define (stdio-environment extra)      ; extra: (listof (cons name value))
  (define e (make-environment-variables))
  (define (put! k v)
    (environment-variables-set! e (string->bytes/utf-8 k) (string->bytes/utf-8 v)))
  (for ([k (in-list STDIO-ENV)]) (let ([v (getenv k)]) (when v (put! k v))))
  (for ([kv (in-list extra)]) (put! (car kv) (cdr kv)))
  e)

(define STDERR-KEEP 8192)

;; What the program printed on its error output, for a message. A stack trace
;; ends in frames, so a line that says "error" is preferred to the last one.
(define (stderr-summary text)
  (define lines (filter (lambda (l) (not (string=? l ""))) (map string-trim (string-split text "\n"))))
  (or (for/first ([l (in-list lines)] #:when (regexp-match? #px"(?i:error|cannot|not found|denied|invalid)" l)) l)
      (and (pair? lines) (list-ref lines (sub1 (length lines))))))

(define (mcp-connect-stdio command args #:init-timeout [t 15] #:env [extra-env '()]
                           #:secrets [secrets '()])
  (define cust (make-custodian))
  (define-values (proc out in err)
    (parameterize ([current-custodian cust]
                   [current-environment-variables (stdio-environment extra-env)])
      (apply subprocess #f #f #f (resolve-cmd command) (map resolve-arg args))))
  ;; Read for the life of the process: nobody did, so a server that logs a lot
  ;; blocked once the pipe was full, and the reason it exited was lost.
  (define said (box ""))
  (define drain
    (parameterize ([current-custodian cust])
      (thread (lambda ()
                (define buf (make-bytes 4096))
                (let loop ()
                  (define n (with-handlers ([exn:fail? (lambda (_) eof)]) (read-bytes-avail! buf err)))
                  (when (exact-integer? n)
                    (define s (string-append (unbox said) (bytes->string/utf-8 (subbytes buf 0 n) #\?)))
                    (set-box! said (substring s (max 0 (- (string-length s) STDERR-KEEP))))
                    (loop)))))))
  (define (shut!)
    (with-handlers ([exn:fail? void]) (subprocess-kill proc #t))
    (custodian-shutdown-all cust))
  (define (exit-reason)
    (sync/timeout 1 proc) (sync/timeout 1 drain)
    (define line (stderr-summary (unbox said)))
    (define code (subprocess-status proc))
    (format "the server program has stopped~a~a"
            (if (exact-integer? code) (format " (exit code ~a)" code) "")
            (if line (string-append ": " (remote-detail (redact line secrets))) " and said nothing")))
  (define (alive?) (eq? (subprocess-status proc) 'running))
  (define (send obj)
    (unless (alive?) (gone! "~a" (exit-reason)))
    (with-handlers ([exn:fail? (lambda (_) (gone! "~a" (exit-reason)))])
      (write-json obj in) (write-char #\newline in) (flush-output in)))
  ;; A slow answer does not end the connection: the reply that arrives late carries
  ;; an older id and is skipped. `limit` is for the whole exchange, not per line.
  (define (rpc obj id secs)
    (define limit (+ (current-inexact-milliseconds) (* 1000 secs)))
    (run-owned cust (+ secs 5)
      (lambda ()
        (send obj)
        (let loop ()
          (define left (/ (- limit (current-inexact-milliseconds)) 1000))
          (define line (sync/timeout (max 0 left) (read-line-evt out 'any)))
          (cond
            [(not line) (error 'mcp "the server did not answer within ~a seconds" secs)]
            [(eof-object? line) (error 'mcp "~a" (exit-reason))]
            [(string=? (string-trim line) "") (loop)]
            [else (define m (parse-json line))
                  (if (and (hash? m) (equal? (hash-ref m 'id #f) id)) (redact-reply m) (loop))])))
      shut!))
  (define (redact-reply m) (redact-error m secrets))
  (define c (mcp-conn rpc (lambda (obj secs) (run-owned cust secs (lambda () (send obj)) shut!))
                      shut! (make-semaphore 1) (box 0) cust alive?))
  (handshake c t) c)

(define (redact-error m secrets)
  (define e (hash-ref m 'error #f))
  (define msg (and (hash? e) (hash-ref e 'message #f)))
  (if (string? msg)
      (hash-set m 'error (hash-set e 'message (redact msg secrets)))
      m))

(define (mcp-connect command args #:init-timeout [t 15])   ; back-compat: stdio
  (mcp-connect-stdio command args #:init-timeout t))

;; ---- Streamable HTTP transport ----------------------------------------------
(define (url-parts u)
  (define uu (string->url u))
  (define ssl? (equal? (url-scheme uu) "https"))
  ;; the path AS WRITTEN, query included: some servers are addressed by one
  (define target
    (url->string (struct-copy url uu [scheme #f] [user #f] [host #f] [port #f] [fragment #f])))
  (values (url-host uu) (or (url-port uu) (if ssl? 443 80)) ssl?
          (if (string-prefix? target "/") target (string-append "/" target))))

(define (header-lookup hdrs name)   ; hdrs: list of bytes/strings "Key: v"; name lowercase
  (for/or ([h (in-list hdrs)])
    (define s (if (bytes? h) (bytes->string/utf-8 h #\?) h))
    (define i (for/or ([k (in-naturals)] [ch (in-string s)]) (and (char=? ch #\:) k)))
    (and i (string-ci=? (substring s 0 i) name) (string-trim (substring s (add1 i))))))

;; The response with this id out of an event stream. It returns as soon as that
;; event is complete: a server may leave the stream open afterwards, and reading
;; to the end of it is reading for ever.
(define (read-event-stream in id)
  (let loop ([data '()])
    (define line (read-line in 'any))
    (define (event)
      (define m (and (pair? data) (parse-json (string-join (reverse data) "\n"))))
      (and (hash? m) (equal? (hash-ref m 'id #f) id) m))
    (cond
      [(eof-object? line) (event)]
      [(string=? line "") (or (event) (loop '()))]
      [(regexp-match #rx"^data: ?(.*)$" line) => (lambda (m) (loop (cons (cadr m) data)))]
      [else (loop data)])))

(define (status-code status)
  (define m (regexp-match #rx#"^[^ ]+ ([0-9]+)" status))
  (if m (string->number (bytes->string/latin-1 (cadr m))) 0))

(define (mcp-connect-http url #:init-timeout [t 20] #:headers [extra '()] #:token [token #f])
  (define cust (current-custodian))
  (define session (box #f))
  (define secrets (if token (list token) '()))
  (define (post obj id secs)          ; id: #f for a notification
    (define-values (host port ssl? path) (url-parts url))
    (define sid (unbox session))
    (define hdrs (append (list "Content-Type: application/json"
                               "Accept: application/json, text/event-stream")
                         (if sid (list (string-append "Mcp-Session-Id: " sid)) '())
                         (if token (list (string-append "Authorization: Bearer " token)) '())
                         extra))
    ;; One custodian per exchange, so a timeout closes the socket the exchange is
    ;; blocked on. The connection is also closed here on the ordinary path:
    ;; http-sendrecv abandons the socket underneath the port and collection does not
    ;; reclaim it, so every MCP call would leak a descriptor for the life of the
    ;; process.
    (define ex-cust (make-custodian cust))
    (define (shut!) (custodian-shutdown-all ex-cust))
    (dynamic-wind void (lambda () (run-owned ex-cust secs
      (lambda ()
        (define hc
          (with-handlers ([exn:fail? (lambda (e)
                                       (if (tls-certificate-failure? (exn-message e))
                                           (error 'mcp "~a" (tls-refusal-message host (exn-message e)))
                                           (error 'mcp "cannot reach the server: ~a"
                                                  ;; Racket's own message is several lines
                                                  (string-join (string-split (exn-message e))))))])
            (http-conn-open host #:ssl? (and ssl? (tls-client-context)) #:port port)))
        (dynamic-wind
          void
          (lambda ()
            (define-values (status rhdrs in0)
              (http-conn-sendrecv! hc path #:method #"POST" #:headers hdrs #:data (jsexpr->bytes obj)))
            (define in (make-limited-input-port in0 MCP-MAX-REPLY #f))
            (define code (status-code status))
            (define (body) (bytes->string/utf-8 (port->bytes in #:close? #f) #\?))
            (cond
              [(not (<= 200 code 299)) (refuse code sid (body))]
              [else
               (let ([new (header-lookup rhdrs "mcp-session-id")]) (when new (set-box! session new)))
               (cond
                 [(not id) (void)]
                 [(regexp-match? #rx"(?i:^text/event-stream)" (or (header-lookup rhdrs "content-type") ""))
                  (reply (read-event-stream in id))]
                 [else (reply (parse-json (body)))])]))
          (lambda () (http-conn-close! hc))))
      shut!)) shut!))
  (define (reply m) (if (hash? m) (redact-error m secrets) m))
  (define (refuse code sid body)
    (define j (parse-json body))
    (define detail
      (if (and (hash? j) (hash-has-key? j 'error) (hash? (hash-ref j 'error)))
          (string-append ": " (redact (rpc-error-detail j) secrets))
          ""))
    (cond
      [(memv code '(401 403))
       (error 'mcp (if token
                       "the server refused the login token (HTTP ~a)"
                       "the server needs a login token (HTTP ~a): set token_env for it in the MCP config")
              code)]
      ;; The session is over: 404 by the specification, 400 from servers that
      ;; restarted and do not know the id. Either way this request was refused.
      [(and sid (memv code '(400 404)))
       (set-box! session #f)
       (gone! "the server ended the session (HTTP ~a)~a" code detail)]
      [else (error 'mcp "the server answered HTTP ~a~a" code detail)]))
  (define c (mcp-conn (lambda (obj id secs) (post obj id secs))
                      (lambda (obj secs) (post obj #f secs))
                      void (make-semaphore 1) (box 0) cust (lambda () #t)))
  (handshake c t) c)

;; ---- tools (transport-agnostic) ---------------------------------------------
(define (mcp-close c) ((mcp-conn-close c)))

(define (mcp-list-tools c)
  (let ([ts (hash-ref (request c "tools/list" (hasheq)) 'tools '())]) (if (list? ts) ts '())))

(define (mcp-call-tool c name args #:timeout [secs MCP-CALL-SECONDS])
  (define r (request c "tools/call" (hasheq 'name name 'arguments args) secs))
  (define content (let ([x (hash-ref r 'content '())]) (if (list? x) x '())))
  (define text
    (string-join
     (for/list ([blk (in-list content)] #:when (and (hash? blk) (equal? (hash-ref blk 'type #f) "text")))
       (format "~a" (hash-ref blk 'text "")))
     "\n"))
  ;; `isError` is how a tool says it failed. Without it a refusal reads as a result.
  (cond
    [(eq? (hash-ref r 'isError #f) #t)
     (string-append "Error: " (if (string=? text "") "the tool failed and said nothing" text))]
    [(and (string=? text "") (pair? content)) "(the tool returned something that is not text)"]
    [else text]))
