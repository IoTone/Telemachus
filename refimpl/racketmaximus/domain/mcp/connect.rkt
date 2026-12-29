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
         mcp-choose! mcp-server-known mcp-config-tools mcp-picked-tools)

;; conn: mcp-conn or #f · error: the last failure, or #f · retry-at: epoch ms before
;; which a failed reconnect is not tried again · custodian: who owns connections
;; known: what the server offered, as it sent it · tools: the registered names
;; choice: 'all or a list of the server's own names · by: who chose (choice.rkt)
(struct server (name open timeout config-tools [conn #:mutable] [error #:mutable] [known #:mutable]
                     [tools #:mutable] [choice #:mutable] [by #:mutable]
                     [retry-at #:mutable] lock custodian))

(define RETRY-SECONDS 10)
(define *servers* (box '()))

;; `status`: "connected" | "down" (it was connected; the next call tries again) |
;; "failed" (it never connected, so its tools are unknown until TMach restarts)
(define (up? s) (let ([c (server-conn s)]) (and c ((mcp-conn-alive? c)))))
(define (mcp-servers)
  (for/list ([s (in-list (unbox *servers*))])
    (define h (hasheq 'name (server-name s) 'tools (server-tools s)
                      'status (cond [(up? s) "connected"]
                                    [(pair? (server-known s)) "down"]
                                    [else "failed"])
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
  (set-server-error! s (remote-detail (exn-message e)))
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
  (and s (begin (set-server-choice! s choice) (set-server-by! s by) (register-tools! s) #t)))

;; #:choose  (server-name config-tools) -> (cons choice who); config-tools is 'all, a
;;           list, or #f. #:before  gets every configured name first.
(define (connect-mcp-servers! config-path #:log [log void] #:before [before void]
                              #:choose [choose (lambda (_name cfg) (cons (or cfg 'all) "config"))])
  (set-box! *servers* '())
  (when (file-exists? config-path)
    (define cfg (with-handlers ([exn:fail? (lambda (e)
                                             (log (format "~a is not valid JSON: ~a" config-path (exn-message e)))
                                             (hasheq))])
                  (call-with-input-file config-path read-json)))
    (define entries (filter hash? (let ([ss (if (hash? cfg) (hash-ref cfg 'servers '()) '())])
                                    (if (list? ss) ss '()))))
    (define (entry-name s) (format "~a" (hash-ref s 'name "mcp")))
    (before (map entry-name entries))
    (for ([s (in-list entries)])
      (define name (entry-name s))
      (define problem (mcp-server-problem s))
      (define cfg-tools (let ([v (hash-ref s 'tools #f)])
                          (cond [problem #f] [(equal? v "all") 'all] [else v])))
      (define choice (choose name cfg-tools))
      (define srv (server name (if problem void (opener s)) (hash-ref s 'timeout MCP-CALL-SECONDS)
                          cfg-tools #f problem '() '() (car choice) (cdr choice)
                          0 (make-semaphore 1) (current-custodian)))
      (set-box! *servers* (append (unbox *servers*) (list srv)))
      (with-handlers ([exn:fail? (lambda (e) (unless problem (note-down! srv e)))])
        (when problem (error 'mcp problem))
        (set-server-known! srv (filter (lambda (t) (and (hash? t) (string? (hash-ref t 'name #f))))
                                       (mcp-list-tools (connection! srv))))
        (register-tools! srv))
      (log (cond
             [(server-error srv) (format "~a: failed — ~a" name (server-error srv))]
             [else
              (format "~a — ~a of ~a tool(s) on~a" name (length (server-tools srv)) (length (server-known srv))
                      (if (and (equal? (server-by srv) "new") (pair? (server-known srv)))
                          (string-append ". It is new: turn some on with `tools` in the config, or PUT /api/mcp/"
                                         name "/tools")
                          ""))]))))
  (mcp-servers))
