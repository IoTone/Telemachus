#lang racket/base

;; domain/mcp/connect.rkt — connect to configured MCP servers and register their
;; tools into the platform registry, so the agent can use them like any other
;; tool (RBAC + per-team activation apply, source = "mcp:<server>").
;;
;; Config (JSON), one entry per server. `command` starts a local program and `url`
;; names a Streamable HTTP server:
;;   { "servers": [
;;       { "name": "fs", "command": "npx", "args": ["-y", "@…/server"],
;;         "env": {"MODE": "ro"}, "env_from": ["GITHUB_TOKEN"] },
;;       { "name": "docs", "url": "https://…/mcp", "token_env": "DOCS_TOKEN", "timeout": 120,
;;         "tools": ["search"] } ] }
;;
;; A CREDENTIAL IS NAMED, NOT WRITTEN: `token_env` and `env_from` hold the names of
;; variables in TMach's own environment, so the file carries no secret.
;;
;; ONLY THE CHOSEN TOOLS ARE REGISTERED (`tools`, or an operator's choice: see
;; choice.rkt). One that is off is not in the registry at all, so no team, agent or
;; workflow can reach it.
;;
;; A tool `t` on server `s` registers as `mcp__<s>__<t>`. Its handler goes through
;; the server's record rather than a connection, so a server that stopped is
;; connected again on the next call.

(require json
         "client.rkt"
         (only-in "../net/remote-detail.rkt" remote-detail)
         "../agent/registry.rkt")

(provide connect-mcp-servers! mcp-servers mcp-server-problem RETRY-SECONDS
         mcp-choose! mcp-server-known mcp-config-tools mcp-picked-tools
         mcp-start-stored! mcp-stop! mcp-reconnect! mcp-server-source mcp-server-status)

;; conn: mcp-conn or #f · error: the last failure, or #f · retry-at: epoch ms before
;; which a failed reconnect is not tried again · custodian: who owns connections
;; known: what the server offered, as it sent it · tools: the registered names
;; choice: 'all or a list of the server's own names · by: who chose (choice.rkt)
;; source: "config" or "stored" · info: kind, url, has_token, timeout for a listing
;; off?: stored and switched off; it is listed and never connected
(struct server (name open timeout config-tools [conn #:mutable] [error #:mutable] [known #:mutable]
                     [tools #:mutable] [choice #:mutable] [by #:mutable]
                     [retry-at #:mutable] lock custodian source info off?))

(define RETRY-SECONDS 10)
(define *servers* (box '()))

;; What the servers belong to, whoever adds them: a request's own custodian closes
;; everything opened under it when the request ends.
(define ROOT (current-custodian))
(define (update-servers! f)
  (let loop () (define old (unbox *servers*)) (unless (box-cas! *servers* old (f old)) (loop))))

;; Finished even if the request that asked for it goes away.
(define (owned thunk)
  (define result (box #f))
  (sync (parameterize ([current-custodian ROOT])
          (thread (lambda ()
                    (set-box! result (with-handlers ([exn:fail? values])
                                       (list (thunk))))))))
  (define r (unbox result))
 (if (pair? r) (car r) (raise r)))

;; One change to the set, or to what is registered, at a time. Nothing that waits for
;; a server runs inside it: one that does not answer would hold up every other change.
(define edit-lock (make-semaphore 1))
(define (editing thunk) (owned (lambda () (call-with-semaphore edit-lock thunk))))

;; `status`: "connected" | "down" (it was connected; the next call tries again) |
;; "failed" (it never connected, so its tools are unknown until it is reconnected) |
;; "off" (switched off by an operator)
(define (up? s) (let ([c (server-conn s)]) (and c ((mcp-conn-alive? c)))))
(define (mcp-servers)
  (for/list ([s (in-list (unbox *servers*))])
    (define h (hasheq 'name (server-name s) 'tools (server-tools s)
                      'status (status-of s) 'source (server-source s) 'info (server-info s)
                      'chosen_by (server-by s)
                      'available (for/list ([t (in-list (server-known s))])
                                   (hasheq 'name (hash-ref t 'name) 'on (on? s t)
                                           'description (format "~a" (hash-ref t 'description ""))
                                           ;; what it costs the model's context when it is on
                                           'chars (string-length (jsexpr->string (mcp-tool->schema (full-name s t) t)))))
                      ;; chosen, and not something this server has: a typo, or a tool it dropped
                      'missing (if (or (eq? (server-choice s) 'all) (null? (server-known s))) '()
                                   (filter (lambda (n) (not (member n (known-names s)))) (server-choice s)))))
    (if (server-error s) (hash-set h 'error (server-error s)) h)))

(define (status-of s)
  (cond [(server-off? s) "off"] [(up? s) "connected"] [(pair? (server-known s)) "down"] [else "failed"]))
(define (mcp-server-status name) (let ([s (find-server name)]) (and s (status-of s))))
(define (mcp-server-source name) (let ([s (find-server name)]) (and s (server-source s))))
(define (full-name s t) (string-append "mcp__" (server-name s) "__" (hash-ref t 'name)))
(define (known-names s) (map (lambda (t) (hash-ref t 'name)) (server-known s)))
(define (on? s t) (or (eq? (server-choice s) 'all) (and (member (hash-ref t 'name) (server-choice s)) #t)))
(define (find-server name) (for/first ([s (in-list (unbox *servers*))] #:when (equal? (server-name s) name)) s))
;; the names this server offers, '() when it never connected, #f when there is no such server
(define (mcp-server-known name) (let ([s (find-server name)]) (and s (known-names s))))
(define (mcp-config-tools name) (let ([s (find-server name)]) (and s (server-config-tools s))))

(define (mcp-tool->schema full-name t)
  (hasheq 'type "function"
          'function (hasheq 'name full-name
                            'description (hash-ref t 'description "")
                            'parameters (let ([p (hash-ref t 'inputSchema #f)])
                                          (if (hash? p) p (hasheq 'type "object" 'properties (hasheq)))))))

(define (now-ms) (current-inexact-milliseconds))

;; ---- configuration ----------------------------------------------------------
;; -> a sentence, or #f. An entry that cannot work says why instead of being skipped.
(define (mcp-server-problem s)
  (define (strings? v) (and (list? v) (andmap string? v)))
  (define (missing names) (for/first ([n (in-list names)] #:unless (nonblank (getenv n))) n))
  (define env (hash-ref s 'env (hasheq)))
  (define from (hash-ref s 'env_from '()))
  (define tok (hash-ref s 'token_env #f))
  (define secs (hash-ref s 'timeout MCP-CALL-SECONDS))
  (cond
    [(not (or (nonblank (hash-ref s 'command #f)) (nonblank (hash-ref s 'url #f))))
     "it needs a `command` or a `url`"]
    [(and (hash-ref s 'url #f) (not (regexp-match? #rx"^https?://[^/]" (hash-ref s 'url))))
     "`url` must start with http:// or https://"]
    [(not (and (hash? env) (andmap string? (hash-values env)))) "`env` must be an object of strings"]
    [(not (strings? from)) "`env_from` must be a list of variable names"]
    [(missing from) => (lambda (n) (format "`env_from` names ~a, which is not set" n))]
    [(and tok (not (string? tok))) "`token_env` must be the name of a variable"]
    [(and tok (not (nonblank (getenv tok)))) (format "`token_env` names ~a, which is not set" tok)]
    [(and tok (not (hash-ref s 'url #f)))
     "`token_env` is for a `url` server; give a local program its variables with `env_from`"]
    [(not (or (not (hash-has-key? s 'tools)) (equal? (hash-ref s 'tools) "all") (strings? (hash-ref s 'tools))))
     "`tools` must be a list of the server's tool names, or \"all\""]
    [(not (and (real? secs) (<= 1 secs 600))) "`timeout` must be between 1 and 600 seconds"]
    [else #f]))

(define (nonblank v) (and (string? v) (not (string=? v "")) v))

(define (opener s)
  (define url (nonblank (hash-ref s 'url #f)))
  (cond
    [url
     (lambda () (mcp-connect-http url #:token (let ([n (hash-ref s 'token_env #f)]) (and n (getenv n)))))]
    [else
     (define args (let ([a (hash-ref s 'args '())])
                    (if (list? a) (map (lambda (x) (format "~a" x)) a) '())))
     (lambda ()
       (define from (for/list ([n (in-list (hash-ref s 'env_from '()))]) (cons n (or (getenv n) ""))))
       (define env (for/list ([(k v) (in-hash (hash-ref s 'env (hasheq)))]) (cons (symbol->string k) v)))
       (mcp-connect-stdio (hash-ref s 'command) args
                          #:env (append env from) #:secrets (map cdr from)))]))

;; ---- one server -------------------------------------------------------------
(define (note-down! s e)
  (define c (server-conn s))
  (set-server-conn! s #f)
  (set-server-error! s (remote-detail (regexp-replace #rx"^mcp: " (exn-message e) "")))
  (when c (with-handlers ([exn:fail? void]) (mcp-close c))))

;; The live connection, opening one if there is none. The new connection belongs to
;; the custodian the servers were first connected under: the caller here is a web
;; request, and what it opens is closed with it.
(define (connection! s)
  (define result (box #f))
  (define t
    (parameterize ([current-custodian (server-custodian s)])
      (thread
       (lambda ()
         (set-box! result
           (with-handlers ([exn:fail? values])
             (call-with-semaphore (server-lock s)
               (lambda ()
                 (cond
                   [(server-conn s) => values]
                   ;; a call that was already running when an operator took it away
                   [(not (memq s (unbox *servers*))) (error 'mcp "~a was changed or removed" (server-name s))]
                   [(< (now-ms) (server-retry-at s))
                    (error 'mcp "~a is not available: ~a" (server-name s) (or (server-error s) "it stopped"))]
                   [else
                    (define c
                      (with-handlers ([exn:fail? (lambda (e)
                                                   (set-server-retry-at! s (+ (now-ms) (* 1000 RETRY-SECONDS)))
                                                   (note-down! s e)
                                                   (raise e))])
                        ((server-open s))))
                    (set-server-conn! s c)
                    (set-server-error! s #f)
                    c])))))))))
  (sync t)
  (define r (unbox result))
  (cond [(mcp-conn? r) r] [(exn? r) (raise r)] [else (error 'mcp "the connection was closed")]))

;; A request the server never acted on (exn:fail:mcp-gone) is sent once more on a new
;; connection. Anything else is reported: the tool may already have run.
(define (call! s tool args)
  (define (go c) (mcp-call-tool c tool args #:timeout (server-timeout s)))
  (define c (connection! s))
  (with-handlers ([exn:fail:mcp-gone?
                   (lambda (e)
                     ;; another caller may have replaced the connection already
                     (when (eq? c (server-conn s)) (note-down! s e))
                     (go (connection! s)))]
                  [exn:fail?
                   (lambda (e)
                     (when (and (eq? c (server-conn s)) (not ((mcp-conn-alive? c)))) (note-down! s e))
                     (raise e))])
    (go c)))

(define (register-tools! s)
  (define source (string-append "mcp:" (server-name s)))
  (define on
    (for/list ([t (in-list (server-known s))] #:when (on? s t))
      (define orig (hash-ref t 'name))
      (tool (full-name s t) (mcp-tool->schema (full-name s t) t) "tools:invoke"
            (lambda (_conn _p args) (call! s orig args)) source #t)))
  (replace-source-tools! source on)
  (set-server-tools! s (map tool-name on)))

;; The registered names of the tools somebody picked one by one. "all" is not a pick.
(define (mcp-picked-tools)
  (for*/list ([s (in-list (unbox *servers*))] #:when (list? (server-choice s))
              [n (in-list (server-tools s))]) n))

;; Make `choice` the set of this server's tools that are on, now. #f: no such server.
(define (mcp-choose! name choice by)
  (define s (find-server name))
  (and s (editing (lambda ()
                    (set-server-choice! s choice) (set-server-by! s by)
                    (when (memq s (unbox *servers*)) (register-tools! s))
                    #t))))

;; Connect, learn the tools and register the chosen ones. Failure is kept on the record.
(define (bring-up! s)
  (with-handlers ([exn:fail? (lambda (e) (note-down! s e))])
    (set-server-retry-at! s 0)
    (set-server-known! s (filter (lambda (t) (and (hash? t) (string? (hash-ref t 'name #f))))
                                 (mcp-list-tools (connection! s)))))
  (editing (lambda () (when (memq s (unbox *servers*)) (register-tools! s)))))

(define (drop! s)
  (update-servers! (lambda (l) (remq s l)))
  (replace-source-tools! (string-append "mcp:" (server-name s)) '())
  (let ([c (server-conn s)])
    (set-server-conn! s #f)
    (when c (with-handlers ([exn:fail? void]) (mcp-close c)))))

;; ---- servers an operator manages while TMach runs (stored.rkt) --------------------
;; Start it, or start it again with what is given now.
(define (mcp-start-stored! name url token timeout #:enabled? on? #:choice choice #:by by #:problem [problem #f])
  (owned
   (lambda ()
     (define s (server name (lambda () (if problem (error 'mcp "~a" problem) (mcp-connect-http url #:token token))) timeout #f #f problem '() '()
                       choice by 0 (make-semaphore 1) ROOT "stored"
                       (hasheq 'kind "url" 'url url 'has_token (and (or token problem) #t) 'timeout timeout)
                       (not on?)))
     (editing (lambda ()
                (let ([old (find-server name)]) (when old (drop! old)))
                (update-servers! (lambda (l) (append l (list s))))))
     (when (and on? (not problem)) (bring-up! s)))))

(define (mcp-stop! name)
  (editing (lambda () (let ([s (find-server name)]) (when s (drop! s))))))

;; Drop the connection, make a new one and read the tool list again. This is also how
;; a server that was not there at boot is brought in without a restart.
(define (mcp-reconnect! name)
  (owned
   (lambda ()
     (define s (find-server name))
     (when (and s (not (server-off? s)))
       (define c (server-conn s))
       (set-server-conn! s #f)
       (when c (with-handlers ([exn:fail? void]) (mcp-close c)))
       (set-server-error! s #f)
       (bring-up! s)))))

;; #:choose  (server-name config-tools) -> (cons choice who); config-tools is 'all, a
;;           list, or #f. #:before  gets every configured name first.
(define (connect-mcp-servers! config-path #:log [log void] #:before [before void]
                              #:choose [choose (lambda (_name cfg) (cons (or cfg 'all) "config"))])
  (set-box! *servers* '())
  (define cfg
    (if (file-exists? config-path)
        (with-handlers ([exn:fail? (lambda (e)
                                     (log (format "~a is not valid JSON: ~a" config-path (exn-message e)))
                                     (hasheq))])
          (call-with-input-file config-path read-json))
        (hasheq)))
  (define entries (filter hash? (let ([ss (if (hash? cfg) (hash-ref cfg 'servers '()) '())])
                                  (if (list? ss) ss '()))))
  (define (entry-name s) (format "~a" (hash-ref s 'name "mcp")))
  ;; Asked with no names too: "nothing was configured here" is what makes the first
  ;; server somebody adds later a new one.
  (before (map entry-name entries))
  (for ([s (in-list entries)])
      (define name (entry-name s))
      (define problem (mcp-server-problem s))
      (define cfg-tools (let ([v (hash-ref s 'tools #f)])
                          (cond [problem #f] [(equal? v "all") 'all] [else v])))
      (define choice (choose name cfg-tools))
      (define secs (hash-ref s 'timeout MCP-CALL-SECONDS))
      (define url (nonblank (hash-ref s 'url #f)))
      (define srv (server name
                          ;; a mistake in the entry fails the same way each time it is tried
                          (if problem (lambda () (error 'mcp "~a" problem)) (opener s)) secs
                          cfg-tools #f #f '() '() (car choice) (cdr choice)
                          0 (make-semaphore 1) (current-custodian) "config"
                          (if url
                              (hasheq 'kind "url" 'url url 'has_token (and (hash-ref s 'token_env #f) #t) 'timeout secs)
                              (hasheq 'kind "program" 'timeout secs))
                          #f))
      (update-servers! (lambda (l) (append l (list srv))))
      (bring-up! srv)
      (log (cond
             [(server-error srv) (format "~a: failed — ~a" name (server-error srv))]
             [else
              (format "~a — ~a of ~a tool(s) on~a" name (length (server-tools srv)) (length (server-known srv))
                      (if (and (equal? (server-by srv) "new") (pair? (server-known srv)))
                          (string-append ". It is new: turn some on with `tools` in the config, or PUT /api/mcp/"
                                         name "/tools")
                          ""))])))
  (mcp-servers))
