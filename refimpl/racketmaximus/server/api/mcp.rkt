#lang racket/base

;; server/api/mcp.rkt — MCP servers over HTTP (#358): list, add, test, edit,
;; reconnect, remove, and choose tools. Every change is `instance:manage`; the list
;; is for anybody signed in, with the operator's half behind `instance:read`.
;;
;; What a caller may add is a server reached by URL. There is no way to name a
;; command here (domain/mcp/stored.rkt says why).

(provide ep-mcp ep-mcp-create ep-mcp-test ep-mcp-update ep-mcp-delete ep-mcp-reconnect
         ep-mcp-tools-put ep-mcp-tools-delete)

(require web-kit json
         (only-in "../../domain/authz/authz.rkt" audit! can? principal-team-id principal-user-id require-perm)
         (only-in "../../domain/authz/peer.rkt" loopback-host?)
         (only-in "../../domain/authz/secretbox.rkt" secrets-enabled?)
         (only-in "../../domain/agent/registry.rkt" all-tools tool-agent? tool-schema tool-source)
         (only-in "../../domain/ai/executor.rkt" max-input-chars)
         (only-in "../../domain/net/fetch.rkt" safe-url)
         (only-in "../../domain/net/remote-detail.rkt" remote-detail)
         "../../domain/mcp/choice.rkt" "../../domain/mcp/connect.rkt" "../../domain/mcp/stored.rkt"
         (only-in "../../domain/mcp/client.rkt" MCP-CALL-SECONDS)
         "../kit.rkt")

(define (find name) (for/first ([s (in-list (mcp-servers))] #:when (equal? (hash-ref s 'name) name)) s))

;; What a caller sees of one server. An address can carry a key in its query, so only
;; somebody who may change it sees all of it.
(define (view p s)
  (cond
    [(not (can? db-conn p "instance:read"))
     (for/hasheq ([k '(name status tools)]) (values k (hash-ref s k)))]
    [else
     (define info (hash-ref s 'info))
     (define url (hash-ref info 'url #f))
     (define base (hash-remove s 'info))
     (define h (for/fold ([h base]) ([(k v) (in-hash info)]) (hash-set h k v)))
     (cond
       [(not url) h]
       [else
        (define h2 (if (can? db-conn p "instance:manage") h (hash-set h 'url (safe-url url))))
        (if (and (hash-ref info 'has_token #f) (clear-text? url)) (hash-set h2 'token_in_clear #t) h2)])]))

;; A token sent over plain HTTP to another machine can be read on the way. Reported,
;; not refused: a private network or a tunnel is an ordinary place for one.
(define (clear-text? url)
  (define o (mcp-origin url))
  (and o (equal? (car o) "http") (not (loopback-host? (cadr o)))))

;; What the agent's tool list costs, in characters of schema: the model is offered
;; what fits in `limit`. Per-team switches are not counted.
(define (tool-room)
  (define-values (mcp other)
    (for/fold ([m 0] [o 0]) ([t (in-list (all-tools))] #:when (tool-agent? t))
      (define n (string-length (jsexpr->string (tool-schema t))))
      (if (regexp-match? #rx"^mcp:" (format "~a" (tool-source t))) (values (+ m n) o) (values m (+ o n)))))
  (hasheq 'limit (max-input-chars) 'mcp_tools mcp 'other_tools other))

(define (ep-mcp req)
  (with-auth req (lambda (p)
    (define servers (for/list ([s (in-list (mcp-servers))]) (view p s)))
    (json-response
     (if (can? db-conn p "instance:read")
         ;; `tokens_sealed`: whether a token typed in now is encrypted in the database
         (hasheq 'servers servers 'room (tool-room) 'tokens_sealed (secrets-enabled?)
                 'can_manage (can? db-conn p "instance:manage"))
         (hasheq 'servers servers))))))

(define (one p name [code 200]) (json-response (hasheq 'server (view p (find name)) 'room (tool-room)) #:code code))
(define (record p name what meta)
  (audit! db-conn #:action (string-append "mcp." what) #:actor-type "user" #:actor-id (principal-user-id p)
          #:team-id (principal-team-id p) #:resource-type "mcp_server" #:resource-id name
          #:meta (jsexpr->string (hash-set meta 'server name))))
(define (given b k) (let ([v (hash-ref b k #f)]) (and v (not (eq? v 'null)) (not (equal? v "")) v)))

(define (ep-mcp-create req)
  (with-auth req (lambda (p)
    (require-perm db-conn p "instance:manage")
    (define b (read-json-body req))
    (define name (hash-ref b 'name ""))
    (define url (hash-ref b 'url ""))
    (define tok (given b 'token))
    (define secs (or (given b 'timeout) MCP-CALL-SECONDS))
    (define on? (hash-ref b 'enabled #t))
    (cond
      [(mcp-stored-problem #:name name #:url url #:token tok #:timeout secs) => (lambda (m) (err m 400))]
      [(or (find name) (mcp-stored-by-name db-conn name)) (err "an MCP server with this name already exists" 409)]
      [else
       (mcp-create! db-conn #:name name #:url url #:token tok #:timeout secs #:enabled? on?
                    #:by (principal-user-id p))
       (record p name "server.added" (hasheq 'url (safe-url url) 'has_token (and tok #t)))
       (one p name 201)]))))

;; Only a stored server can be changed here. The config file owns the others.
(define (with-stored name k)
  (define s (mcp-stored-by-name db-conn name))
  (cond
    [(equal? (mcp-server-source name) "config")
     (err "this server is set in the config file; change it there and restart" 409)]
    [(not s) (err "no such MCP server" 404)]
    [else (k s)]))

(define (ep-mcp-update req name)
  (with-auth req (lambda (p)
    (require-perm db-conn p "instance:manage")
    (define b (read-json-body req))
    (with-stored name (lambda (s)
      (define url (or (given b 'url) (hash-ref s 'url)))
      (define tok (cond [(not (hash-has-key? b 'token)) 'keep] [else (given b 'token)]))
      (define secs (or (given b 'timeout) (hash-ref s 'timeout)))
      (define on? (hash-ref b 'enabled (hash-ref s 'enabled)))
      (cond
        [(mcp-stored-problem #:url url #:token (and (string? tok) tok) #:timeout secs) => (lambda (m) (err m 400))]
        [(and (eq? tok 'keep) (hash-ref s 'has_token) (not (equal? (mcp-origin url) (mcp-origin (hash-ref s 'url)))))
         (err "the login token was given for a different address; enter it again, or remove it" 400)]
        [else
         (mcp-update! db-conn name #:url url #:token tok #:timeout secs #:enabled? on?)
         (record p name "server.changed"
                 (hasheq 'url (safe-url url) 'enabled on?
                         'token (cond [(eq? tok 'keep) "kept"] [tok "set"] [else "removed"])))
         (one p name)]))))))

(define (ep-mcp-delete req name)
  (with-auth req (lambda (p)
    (require-perm db-conn p "instance:manage")
    (with-stored name (lambda (s)
      (mcp-delete! db-conn name)
      (record p name "server.removed" (hasheq 'url (safe-url (hash-ref s 'url))))
      (json-response (hasheq 'ok #t 'removed name)))))))

;; Any server, the config file's too: a second try at one that was not there at boot.
(define (ep-mcp-reconnect req name)
  (with-auth req (lambda (p)
    (require-perm db-conn p "instance:manage")
    (cond
      [(not (find name)) (err "no such MCP server" 404)]
      [else (mcp-reconnect! name) (one p name)]))))

;; Try an address before saving it. The answer is 200 either way: the test ran, and
;; `ok` says what it found.
(define (ep-mcp-test req)
  (with-auth req (lambda (p)
    (require-perm db-conn p "instance:manage")
    (define b (read-json-body req))
    (define url (hash-ref b 'url ""))
    (define tok (given b 'token))
    (cond
      [(mcp-stored-problem #:url url #:token tok) => (lambda (m) (err m 400))]
      [else
       (json-response
        (with-handlers ([exn:fail? (lambda (e) (hasheq 'ok #f 'error (remote-detail (regexp-replace #rx"^mcp: " (exn-message e) ""))))])
          (define tools (mcp-probe url tok 20))
          (hasheq 'ok #t
                  'tools (for/list ([t (in-list tools)] #:when (and (hash? t) (string? (hash-ref t 'name #f))))
                           (hasheq 'name (hash-ref t 'name)
                                   'description (format "~a" (hash-ref t 'description "")))))))]))))

;; ---- which tools are on (choice.rkt) ------------------------------------------------
(define (tools-changed p name choice)
  (record p name "tools" (hasheq 'tools (if (eq? choice 'all) "all" choice)))
  (one p name))

(define (ep-mcp-tools-put req name)
  (with-auth req (lambda (p)
    (require-perm db-conn p "instance:manage")
    (define v (hash-ref (read-json-body req) 'tools #f))
    (define known (mcp-server-known name))
    ;; `GET /api/mcp` lists registered names too, so either spelling is taken
    (define prefix (string-append "mcp__" name "__"))
    (define (short n) (if (and (> (string-length n) (string-length prefix))
                               (string=? prefix (substring n 0 (string-length prefix))))
                          (substring n (string-length prefix)) n))
    (cond
      [(not known) (err "no such MCP server" 404)]
      [(null? known) (err "this server has not connected, so its tools are not known yet" 409)]
      [(equal? v "all") (mcp-choice-set! db-conn name 'all) (mcp-choose! name 'all "operator")
                        (tools-changed p name 'all)]
      [(not (and (list? v) (andmap string? v))) (err "`tools` must be a list of tool names, or \"all\"" 400)]
      [else
       (define want (map short v))
       (define wrong (for/first ([n (in-list want)] #:unless (member n known)) n))
       (cond
         [wrong (err (format "~a has no tool called ~a" name wrong) 400)]
         [else
          (define chosen (filter (lambda (n) (member n want)) known))
          (mcp-choice-set! db-conn name chosen)
          (mcp-choose! name chosen "operator")
          (tools-changed p name chosen)])]))))

(define (ep-mcp-tools-delete req name)
  (with-auth req (lambda (p)
    (require-perm db-conn p "instance:manage")
    (cond
      [(not (mcp-server-known name)) (err "no such MCP server" 404)]
      [else
       (mcp-choice-clear! db-conn name)
       (define c (mcp-tool-choice db-conn name (mcp-config-tools name)))
       (mcp-choose! name (car c) (cdr c))
       (tools-changed p name (car c))]))))
