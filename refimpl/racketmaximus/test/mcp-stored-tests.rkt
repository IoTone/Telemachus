#lang racket/base

;; test/mcp-stored-tests.rkt — MCP servers added while TMach runs (#358).
;;   raco test test/mcp-stored-tests.rkt

(require rackunit racket/string racket/port racket/tcp racket/runtime-path json db-kit/portable
         "db-fixture.rkt" "../domain/authz/authz.rkt" "../domain/authz/secretbox.rkt"
         "../domain/mcp/connect.rkt" "../domain/mcp/stored.rkt" "../domain/mcp/choice.rkt"
         "../domain/agent/registry.rkt"
         (only-in "../cli/telemachus-secrets.rkt" rewrap))

(define-runtime-path nowhere "no-such-mcp.json")
(define KEY (make-string 64 #\a))
(define (with-var name v thunk)
  (define old (getenv name))
  (dynamic-wind (lambda () (putenv name v)) thunk (lambda () (putenv name (or old "")))))
(define (with-key k thunk) (with-var "TMACH_SECRET_KEY" k thunk))

;; A server that needs `token` when one is set, and names itself in its answers.
(define up? (box #t))
(define seen (box '()))                    ; the Authorization headers it was sent
(define (serve token)
  (define l (tcp-listen 0 32 #t "127.0.0.1"))
  (define-values (_h port _r _p) (tcp-addresses l #t))
  (thread
   (lambda ()
     (let loop ()
       (define-values (i o) (tcp-accept l))
       (thread (lambda ()
         (with-handlers ([exn:fail? void])
           (define hs (let hl ([a '()]) (define x (read-line i 'return-linefeed))
                        (if (or (eof-object? x) (string=? x "")) a (hl (cons x a)))))
           (define n (for/or ([h hs]) (let ([m (regexp-match #rx"(?i:^content-length: *([0-9]+))" h)]) (and m (string->number (cadr m))))))
           (define m (bytes->jsexpr (read-bytes n i)))
           (define auth (for/first ([h hs] #:when (regexp-match? #rx"^Authorization" h)) h))
           (set-box! seen (cons auth (unbox seen)))
           (define ok? (and (unbox up?) (or (not token) (equal? auth (string-append "Authorization: Bearer " token)))))
           (define body
             (jsexpr->string
              (hasheq 'jsonrpc "2.0" 'id (hash-ref m 'id 'null)
                      'result (case (hash-ref m 'method)
                                [("tools/list") (hasheq 'tools (list (hasheq 'name "one") (hasheq 'name "two")))]
                                [("tools/call") (hasheq 'content (list (hasheq 'type "text" 'text "done")))]
                                [else (hasheq)]))))
           (fprintf o "HTTP/1.1 ~a X\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n~a"
                    (cond [ok? 200] [(unbox up?) 401] [else 503]) (if ok? body "")))
         (close-output-port o)))
       (loop))))
  (format "http://127.0.0.1:~a/mcp" port))

(define (srv n) (for/first ([s (mcp-servers)] #:when (equal? (hash-ref s 'name) n)) s))
(define (status n) (let ([s (srv n)]) (and s (hash-ref s 'status))))
(define (call n) ((tool-handler (tool-by-name n)) #f #f (hasheq)))
(define (fresh)
  (define c (fresh-db)) (define-values (u _t) (bootstrap! c #:username "alice"))
  (connect-mcp-servers! nowhere #:before (lambda (ns) (mcp-remember-existing! c ns)))
  (values c u))
(define (raw c n) (query-value c "SELECT token FROM mcp_servers WHERE name = ?" n))

(test-case "added while running: connected at once, its tools off, then usable, then gone"
  (define-values (c u) (fresh))
  (define url (serve "tok-abc"))
  (with-key KEY (lambda ()
    (mcp-create! c #:name "s1" #:url url #:token "tok-abc" #:by u)
    (check-equal? (status "s1") "connected")
    (check-equal? (hash-ref (srv "s1") 'tools) '() "a new server starts with nothing on")
    (check-equal? (hash-ref (srv "s1") 'chosen_by) "new")
    (mcp-choice-set! c "s1" '("one")) (mcp-choose! "s1" '("one") "operator")
    (check-equal? (call "mcp__s1__one") "done")
    (mcp-delete! c "s1")
    (check-false (srv "s1")) (check-false (tool-by-name "mcp__s1__one"))
    ;; the same name again is a different server: the old choice does not apply
    (mcp-create! c #:name "s1" #:url url #:token "tok-abc" #:by u)
    (check-equal? (hash-ref (srv "s1") 'tools) '()))))

(test-case "the token is sealed, bound to its row, never listed, and rotated with the rest"
  (define-values (c u) (fresh))
  (define url (serve "tok-abc"))
  (with-key KEY (lambda ()
    (mcp-create! c #:name "a" #:url url #:token "tok-abc" #:by u)
    (check-true (string-prefix? (raw c "a") "enc:v1:"))
    (check-false (regexp-match? #rx"tok-abc" (format "~s~s" (mcp-servers) (mcp-stored-list c))))
    (check-equal? (hash-ref (car (mcp-stored-list c)) 'has_token) #t)
    ;; one row's sealed token does not open in another
    (mcp-create! c #:name "b" #:url url #:token "other" #:by u)
    (query-exec c "UPDATE mcp_servers SET token = ? WHERE name = 'b'" (raw c "a"))
    (mcp-connect-stored! c)
    (check-equal? (status "b") "failed")
    (check-regexp-match #rx"cannot be read" (hash-ref (srv "b") 'error))
    (check-equal? (status "a") "connected" "and the others still start")
    (mcp-reconnect! "b")
    (check-regexp-match #rx"cannot be read" (hash-ref (srv "b") 'error) "never tried without its token")
    (query-exec c "DELETE FROM mcp_servers WHERE name = 'b'")))
  (define before (raw c "a"))
  (with-var "TMACH_SECRET_KEY_OLD" KEY
    (lambda () (with-key (make-string 64 #\b) (lambda ()
                 (parameterize ([current-output-port (open-output-nowhere)]) (rewrap c))
                 (check-not-equal? (raw c "a") before)
                 (mcp-connect-stored! c) (check-equal? (status "a") "connected"))))))

(test-case "a change is used from the next call; off means not connected"
  (define-values (c u) (fresh))
  (define url (serve "right"))
  (mcp-create! c #:name "e" #:url url #:token "wrong" #:by u)
  (check-equal? (status "e") "failed")
  (check-regexp-match #rx"refused the login token" (hash-ref (srv "e") 'error))
  (mcp-update! c "e" #:url url #:token "right" #:timeout 5 #:enabled? #t)
  (check-equal? (status "e") "connected")
  (mcp-update! c "e" #:url url #:token 'keep #:timeout 6 #:enabled? #t)
  (check-equal? (status "e") "connected" "a token left out is kept")
  (set-box! seen '())
  (mcp-update! c "e" #:url url #:token 'keep #:timeout 6 #:enabled? #f)
  (check-equal? (status "e") "off")
  (mcp-reconnect! "e") (mcp-connect-stored! c)
  (check-equal? (status "e") "off")
  (check-equal? (unbox seen) '() "nothing was sent to it")
  (mcp-update! c "e" #:url url #:token #f #:timeout 6 #:enabled? #t)
  (check-equal? (status "e") "failed" "the token was removed"))

(test-case "a server that was not there at start is brought in without a restart"
  (define-values (c u) (fresh))
  (define url (serve #f))
  (set-box! up? #f)
  (mcp-create! c #:name "late" #:url url #:by u)
  (check-equal? (status "late") "failed")
  (check-equal? (hash-ref (srv "late") 'error) "the server answered HTTP 503")
  (set-box! up? #t)
  (mcp-reconnect! "late")
  (check-equal? (status "late") "connected")
  (check-equal? (length (hash-ref (srv "late") 'available)) 2)
  (check-false (hash-ref (srv "late") 'error #f)))

(test-case "a slow server holds up nobody else"
  (define-values (c u) (fresh))
  (define hole (tcp-listen 0 8 #t "127.0.0.1"))        ; accepts and never answers
  (define-values (_h port _r _p) (tcp-addresses hole #t))
  (define slow (thread (lambda () (mcp-create! c #:name "slow" #:url (format "http://127.0.0.1:~a/" port) #:by u))))
  (sleep 0.5)
  (define t0 (current-inexact-milliseconds))
  (mcp-create! c #:name "quick" #:url (serve #f) #:by u)
  (check-true (< (- (current-inexact-milliseconds) t0) 3000))
  (check-equal? (status "quick") "connected")
  (mcp-delete! c "slow")                                 ; while it is still connecting
  (check-false (srv "slow"))
  (kill-thread slow))

(test-case "what may be stored"
  (define P mcp-stored-problem)
  (check-false (P #:name "ok-1_a" #:url "https://h.example/mcp?x=1" #:token "abc" #:timeout 60))
  (for ([n '("" "a b" "a__b" "../x" "é" "-a")]) (check-true (string? (P #:name n)) n))
  (for ([u '("" "ftp://h/" "npx -y thing" "https://" "https://u:p@h/" "https://h/ x" "file:///etc/passwd")])
    (check-true (string? (P #:url u)) u))
  (for ([t '("a b" "a\r\nX-Other: 1" "é")]) (check-true (string? (P #:token t)) t))
  (for ([s '(0 601 1.5 "9")]) (check-true (string? (P #:timeout s))))
  (check-equal? (mcp-origin "https://H.example/a") (mcp-origin "https://h.example:443/b?c"))
  (check-not-equal? (mcp-origin "https://h.example/") (mcp-origin "http://h.example/")))

(test-case "a test keeps nothing"
  (define-values (c u) (fresh))
  (define url (serve "t"))
  (check-equal? (length (mcp-probe url "t" 5)) 2)
  (check-exn #rx"needs a login token" (lambda () (mcp-probe url #f 5)))
  (check-equal? (mcp-servers) '()) (check-equal? (mcp-stored-list c) '()))

(test-case "an instance that had no MCP servers has nothing to preserve"
  ;; no config file at all, then a server appears: it is new, not `existing`
  (define-values (c _u) (fresh))
  (mcp-remember-existing! c '("first"))
  (check-equal? (mcp-tool-choice c "first" #f) '(() . "new")))
