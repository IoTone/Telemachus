#lang racket/base

;; domain/mcp/stored.rkt — MCP servers added while TMach is running (#358).
;;
;; ONLY A SERVER REACHED BY URL CAN BE STORED. A local program is a command run on
;; the host as TMach's user, so it is added in the config file, by somebody with a
;; shell there, and never over HTTP. There is no column to put a command in.
;;
;; The token is sealed whenever a key is configured, is never returned, and is
;; rotated by `telemachus-secrets rewrap`. It belongs to the address it was given
;; for: moving a server to another host needs the token again, or an edit would be a
;; way to have it sent somewhere its owner did not choose.
;;
;; The config file owns its names. A stored server with the same name as one in the
;; file is not connected.

(require db-kit/portable racket/string net/url
         "../db/id.rkt" "../authz/sealed.rkt"
         "client.rkt" "connect.rkt" "choice.rkt")

(provide mcp-stored-list mcp-stored-by-name mcp-stored-problem mcp-origin
         mcp-create! mcp-update! mcp-delete! mcp-connect-stored! mcp-probe)

(define-sealed-column "mcp_servers.token" (seal-token unseal-token) (id) #:credential)

(define COLS "id, name, url, token, timeout_seconds, enabled")
(define (row->server r)
  (hasheq 'id (vector-ref r 0) 'name (vector-ref r 1) 'url (vector-ref r 2)
          'has_token (not (sql-null? (vector-ref r 3)))
          'timeout (vector-ref r 4) 'enabled (not (zero? (vector-ref r 5)))))
(define (mcp-stored-list conn)
  (map row->server (query-rows conn (string-append "SELECT " COLS " FROM mcp_servers ORDER BY name"))))
(define (mcp-stored-by-name conn name)
  (define r (query-maybe-row conn (string-append "SELECT " COLS " FROM mcp_servers WHERE name = ?") name))
  (and r (row->server r)))
(define (token-of conn id)
  (define v (query-value conn "SELECT token FROM mcp_servers WHERE id = ?" id))
  (and (not (sql-null? v)) (unseal-token id v)))

;; ---- what may be stored -----------------------------------------------------
(define (parsed u) (with-handlers ([exn:fail? (lambda (_) #f)]) (string->url u)))

;; scheme, host and port: what a token was given for
(define (mcp-origin u)
  (define p (parsed u))
  (and p (list (url-scheme p) (and (url-host p) (string-downcase (url-host p)))
               (or (url-port p) (if (equal? (url-scheme p) "https") 443 80)))))

;; -> a sentence or #f. A key that is not given is not checked, so a patch can ask too.
(define (mcp-stored-problem #:name [name #f] #:url [url #f] #:token [token #f] #:timeout [secs #f])
  (cond
    ;; a tool is called mcp__<name>__<tool>, and model servers accept only these characters
    [(and name (not (and (string? name) (regexp-match? #px"^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$" name)
                         (not (regexp-match? #rx"__" name)))))
     "`name` must be 1 to 32 letters, digits, dashes or underscores, with no double underscore"]
    [(and url (not (and (string? url) (regexp-match? #px"^https?://[^/\\s]+[^\\s]*$" url)
                        (let ([p (parsed url)]) (and p (url-host p) (not (string=? (url-host p) "")))))))
     "`url` must be a web address starting with http:// or https://"]
    [(and url (url-user (parsed url)))
     "`url` must not contain a user name or password; give the login token separately"]
    [(and token (not (and (string? token) (regexp-match? #px"^[!-~]{1,4096}$" token))))
     "`token` must be one line of printable characters with no spaces"]
    [(and secs (not (and (exact-integer? secs) (<= 1 secs 600)))) "`timeout` must be 1 to 600 seconds"]
    [else #f]))

;; ---- the running set follows the table ----------------------------------------
(define (start! conn s)
  (define name (hash-ref s 'name))
  (define tok (and (hash-ref s 'has_token)
                   ;; a key that was rotated away costs this server, not the start
                   (with-handlers ([exn:fail? (lambda (_) 'unreadable)]) (token-of conn (hash-ref s 'id)))))
  (define choice (mcp-tool-choice conn name #f))
  (mcp-start-stored! name (hash-ref s 'url) (and (string? tok) tok) (hash-ref s 'timeout)
                     #:enabled? (hash-ref s 'enabled) #:choice (car choice) #:by (cdr choice)
                     #:problem (and (eq? tok 'unreadable)
                                    "its login token cannot be read with the current secret key; enter it again")))

;; At boot. Together, not in turn: one that does not answer costs its own time only.
(define (mcp-connect-stored! conn #:log [log void])
  (define rows (mcp-stored-list conn))
  (for-each sync
    (for/list ([s (in-list rows)])
      (thread
       (lambda ()
         (define name (hash-ref s 'name))
         (cond
           [(equal? (mcp-server-source name) "config")
            (log (format "~a: not connected — the config file has a server with this name" name))]
           [else
            (start! conn s)
            (log (format "~a: ~a" name (mcp-server-status name)))]))))))

(define (mcp-create! conn #:name name #:url url #:token [token #f] #:timeout [secs MCP-CALL-SECONDS]
                     #:enabled? [on? #t] #:by user-id)
  (define id (new-id))
  (query-exec conn
    (string-append "INSERT INTO mcp_servers (id, name, url, token, timeout_seconds, enabled, created_by, "
                   "created_epoch, updated_epoch) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
    id name url (if token (seal-token id token) sql-null) secs (if on? 1 0) user-id
    (current-seconds) (current-seconds))
  ;; a server of this name removed earlier may have left a choice behind
  (mcp-choice-clear! conn name)
  (start! conn (mcp-stored-by-name conn name)))

;; #:token  a string sets it, #f removes it, 'keep leaves it
(define (mcp-update! conn name #:url url #:token token #:timeout secs #:enabled? on?)
  (define s (mcp-stored-by-name conn name))
  (define id (hash-ref s 'id))
  (query-exec conn
    "UPDATE mcp_servers SET url = ?, timeout_seconds = ?, enabled = ?, updated_epoch = ? WHERE id = ?"
    url secs (if on? 1 0) (current-seconds) id)
  (unless (eq? token 'keep)
    (query-exec conn "UPDATE mcp_servers SET token = ? WHERE id = ?" (if token (seal-token id token) sql-null) id))
  (start! conn (mcp-stored-by-name conn name)))

(define (mcp-delete! conn name)
  (query-exec conn "DELETE FROM mcp_servers WHERE name = ?" name)
  (mcp-choice-clear! conn name)
  (mcp-stop! name))

;; Connect once, list the tools, keep nothing. -> (listof tool) or raises
(define (mcp-probe url token secs)
  (define c (mcp-connect-http url #:token token #:init-timeout (min secs 20)))
  (dynamic-wind void (lambda () (mcp-list-tools c)) (lambda () (mcp-close c))))
