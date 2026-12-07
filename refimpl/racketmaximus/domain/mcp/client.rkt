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

(require (only-in "../net/remote-detail.rkt" remote-detail)
         (only-in "../net/tls.rkt" tls-client-context))

(require (only-in "../../config.rkt" impl-root app-version) json
         racket/string
         racket/port
         racket/system
         net/url
         net/http-client)

(provide (struct-out mcp-conn)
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
(struct mcp-conn (rpc notify close lock id-box) #:transparent)

(define (parse-json s) (with-handlers ([exn:fail? (lambda (_) #f)]) (string->jsexpr s)))

;; ---- transport-agnostic request/notify + handshake --------------------------
(define (request c method params [secs 20])
  (call-with-semaphore (mcp-conn-lock c)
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
        [(hash-has-key? resp 'error)
         (error 'mcp "~a" (remote-detail (let ([e (hash-ref resp 'error)])
                                           (and (hash? e) (hash-ref e 'message #f)))
                                         #:absent "the server refused and said nothing"))]
        [else (hash-ref resp 'result (hasheq))]))))

(define (notify c method params)
  (call-with-semaphore (mcp-conn-lock c)
    (lambda () ((mcp-conn-notify c) (hasheq 'jsonrpc "2.0" 'method method 'params params)))))

(define (handshake c secs)
  (request c "initialize"
           (hasheq 'protocolVersion "2024-11-05" 'capabilities (hasheq)
                   'clientInfo (hasheq 'name "telemachus" 'version mcp-client-version))
           secs)
  (notify c "notifications/initialized" (hasheq)))

;; ---- stdio transport --------------------------------------------------------
(define (resolve-cmd command)
  (cond [(absolute-path? command) command]
        [(find-executable-path command) => values]
        [else command]))

(define (read-line/timeout port secs)
  (let ([r (sync/timeout secs (read-line-evt port 'any))]) (if r r eof)))

;; A config's relative script path (e.g. "test/mock-mcp.rkt") means "relative to the
;; implementation", not "relative to wherever the server happened to be started" —
;; which was already broken when running from another directory, and is guaranteed
;; broken for a packaged install whose CWD is arbitrary.
(define (resolve-arg a)
  (if (and (string? a) (regexp-match #rx"[.]rkt$" a) (not (absolute-path? a))
           (file-exists? (build-path impl-root a)))
      (path->string (build-path impl-root a))
      a))

(define (mcp-connect-stdio command args #:init-timeout [t 15])
  (define-values (proc out in err)
    (apply subprocess #f #f #f (resolve-cmd command) (map resolve-arg args)))
  (define (send obj) (write-json obj in) (write-char #\newline in) (flush-output in))
  (define (rpc obj id secs)
    (send obj)
    (let loop ()
      (define line (read-line/timeout out secs))
      (cond
        [(eof-object? line) (error 'mcp "no response from server")]
        [(string=? (string-trim line) "") (loop)]
        [else (define m (parse-json line))
              (if (and (hash? m) (equal? (hash-ref m 'id #f) id)) m (loop))])))
  (define c (mcp-conn rpc send
                      (lambda () (with-handlers ([exn:fail? void]) (close-output-port in) (subprocess-kill proc #t)))
                      (make-semaphore 1) (box 0)))
  (handshake c t) c)

(define (mcp-connect command args #:init-timeout [t 15])   ; back-compat: stdio
  (mcp-connect-stdio command args #:init-timeout t))

;; ---- Streamable HTTP transport ----------------------------------------------
(define (url-parts u)
  (define uu (string->url u))
  (define ssl? (equal? (url-scheme uu) "https"))
  (values (url-host uu) (or (url-port uu) (if ssl? 443 80)) ssl?
          (string-append "/" (string-join (map path/param-path (url-path uu)) "/"))))

(define (header-lookup hdrs name)   ; hdrs: list of bytes/strings "Key: v"; name lowercase
  (for/or ([h (in-list hdrs)])
    (define s (if (bytes? h) (bytes->string/utf-8 h) h))
    (define i (for/or ([k (in-naturals)] [ch (in-string s)]) (and (char=? ch #\:) k)))
    (and i (string-ci=? (substring s 0 i) name) (string-trim (substring s (add1 i))))))

;; parse an HTTP body (application/json OR text/event-stream) → the response for id
(define (parse-http-body body id)
  (cond
    [(regexp-match? #rx"(?m:^data:)" body)
     (for/or ([line (in-list (string-split body "\n"))] #:when (string-prefix? (string-trim line) "data:"))
       (define m (parse-json (string-trim (substring (string-trim line) 5))))
       (and (hash? m) (equal? (hash-ref m 'id #f) id) m))]
    [else (parse-json body)]))

(define (mcp-connect-http url #:init-timeout [t 20] #:headers [extra '()])
  (define session (box #f))
  (define (post obj)
    (define-values (host port ssl? path) (url-parts url))
    (define hdrs (append (list "Content-Type: application/json"
                               "Accept: application/json, text/event-stream")
                         (if (unbox session) (list (string-append "Mcp-Session-Id: " (unbox session))) '())
                         extra))
    ;; Open and close the connection here, as the LLM client helpers do. http-sendrecv abandons the
    ;; socket underneath the port and collection does not reclaim it, so every MCP call would leak a
    ;; descriptor for the life of the process.
    (define hc (http-conn-open host #:ssl? (and ssl? (tls-client-context)) #:port port))
    (dynamic-wind
      void
      (lambda ()
        (define-values (_status rhdrs in)
          (http-conn-sendrecv! hc path #:method #"POST" #:headers hdrs #:data (jsexpr->bytes obj)))
        (let ([sid (header-lookup rhdrs "mcp-session-id")]) (when sid (set-box! session sid)))
        (define body (port->string in))
        (close-input-port in)
        body)
      (lambda () (http-conn-close! hc))))
  (define c (mcp-conn (lambda (obj id secs) (parse-http-body (post obj) id))
                      (lambda (obj) (post obj) (void))
                      void (make-semaphore 1) (box 0)))
  (handshake c t) c)

;; ---- tools (transport-agnostic) ---------------------------------------------
(define (mcp-close c) ((mcp-conn-close c)))

(define (mcp-list-tools c)
  (let ([ts (hash-ref (request c "tools/list" (hasheq)) 'tools '())]) (if (list? ts) ts '())))

(define (mcp-call-tool c name args)
  (define r (request c "tools/call" (hasheq 'name name 'arguments args)))
  (define content (let ([x (hash-ref r 'content '())]) (if (list? x) x '())))
  (string-join
   (for/list ([blk (in-list content)] #:when (and (hash? blk) (equal? (hash-ref blk 'type #f) "text")))
     (format "~a" (hash-ref blk 'text "")))
   "\n"))
