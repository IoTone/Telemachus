#lang racket/base

;; test/mcp-robust-tests.rkt — what the MCP client does with a server that is slow,
;; stopped, locked or badly configured (#358).   raco test test/mcp-robust-tests.rkt

(require rackunit racket/string racket/runtime-path racket/file racket/tcp json
         "../domain/mcp/client.rkt" "../domain/mcp/connect.rkt"
         "../domain/agent/registry.rkt" "../domain/agent/run.rkt"
         "../domain/ai/prompt-fit.rkt")

(define-runtime-path local "mock-mcp-local.rkt")

(define (message thunk)
  (with-handlers ([exn:fail? exn-message]) (thunk) "it did not fail"))
;; `s` is evaluated once: it is often a call whose effects are being counted
(define-syntax-rule (has? rx s) (let ([v s]) (check-true (regexp-match? rx v) (format "got: ~a" v))))
(define-syntax-rule (lacks? rx s) (let ([v s]) (check-false (regexp-match? rx v) (format "got: ~a" v))))
(define (seconds thunk)
  (define t (current-inexact-milliseconds)) (thunk) (/ (- (current-inexact-milliseconds) t) 1000))

(define (with-env kvs thunk)
  (define old (for/list ([kv kvs]) (cons (car kv) (getenv (car kv)))))
  (define (set-all l)
    (for ([kv l]) (if (cdr kv) (putenv (car kv) (cdr kv))
                      (environment-variables-set! (current-environment-variables)
                                                  (string->bytes/utf-8 (car kv)) #f))))
  (dynamic-wind (lambda () (set-all kvs)) thunk (lambda () (set-all old))))

;; Connect the given server entries and hand their status list to `use`.
(define (with-servers entries use)
  (define cfg (make-temporary-file "tmx-mcp-~a.json"))
  (call-with-output-file cfg #:exists 'truncate (lambda (o) (write-json (hasheq 'servers entries) o)))
  (define logged '())
  (connect-mcp-servers! cfg #:log (lambda (s) (set! logged (cons s logged))))
  (delete-file cfg)
  (use (string-join (reverse logged) "\n")))
(define (call name) ((tool-handler (tool-by-name name)) #f #f (hasheq)))
(define (status n) (for/first ([s (mcp-servers)] #:when (equal? (hash-ref s 'name) n)) s))
(define (local-entry name . more)
  (apply hasheq 'name name 'command "racket" 'args (list (path->string local)) more))

;; ---- an HTTP server scripted per request --------------------------------------
;; `answer`: (method headers) -> (list status headers body stay-open?)
(define (with-http answer use)
  (define cust (make-custodian))
  (parameterize ([current-custodian cust])
    (define l (tcp-listen 0 16 #t "127.0.0.1"))
    (define-values (_h port _r _p) (tcp-addresses l #t))
    (thread
     (lambda ()
       (let loop ()
         (define-values (i o) (tcp-accept l))
         (thread
          (lambda ()
            (with-handlers ([exn:fail? void])
              (define line (read-line i 'return-linefeed))
              (define hs (let hl ([a '()]) (define x (read-line i 'return-linefeed))
                           (if (or (eof-object? x) (string=? x "")) a (hl (cons x a)))))
              (define n (for/or ([h hs]) (let ([m (regexp-match #rx"(?i:^content-length: *([0-9]+))" h)])
                                           (and m (string->number (cadr m))))))
              (define msg (bytes->jsexpr (read-bytes n i)))
              (define a (answer msg (cons line hs)))
              (define body (if (string? (caddr a)) (caddr a) (jsexpr->string (caddr a))))
              (fprintf o "HTTP/1.1 ~a X\r\n~aConnection: close\r\n\r\n~a" (car a)
                       (apply string-append (map (lambda (h) (string-append h "\r\n")) (cadr a))) body)
              (flush-output o)
              (when (cadddr a) (sleep 30))
              (close-output-port o))))
         (loop))))
    (dynamic-wind void
                  (lambda () (parameterize ([current-custodian (make-custodian)])
                               (use (format "http://127.0.0.1:~a/mcp" port))))
                  (lambda () (custodian-shutdown-all cust)))))
(define (rpc msg result) (hasheq 'jsonrpc "2.0" 'id (hash-ref msg 'id 'null) 'result result))
(define (ordinary msg)
  (rpc msg (case (hash-ref msg 'method)
             [("tools/list") (hasheq 'tools (list (hasheq 'name "t")))]
             [("tools/call") (hasheq 'content (list (hasheq 'type "text" 'text "ok")))]
             [else (hasheq)])))
(define JSON '("Content-Type: application/json"))

;; ---- secrets ---------------------------------------------------------------------
(test-case "a local server gets the variables it needs and none of TMach's"
  (with-env '(("TMACH_SECRET_KEY" . "k") ("DATABASE_URL" . "postgres://u:p@h/d") ("MOCK_TOKEN" . "abcd1234")
              ("UNNAMED_THING" . "x"))
    (lambda ()
      (with-servers (list (local-entry "e1" 'env (hasheq 'MODE "ro") 'env_from '("MOCK_TOKEN")))
        (lambda (_)
          (define got (string-split (call "mcp__e1__env")))
          (check-true (and (member "PATH" got) #t))
          (check-true (and (member "MODE" got) #t) "`env` is given")
          (check-true (and (member "MOCK_TOKEN" got) #t) "`env_from` is given")
          (for ([n '("TMACH_SECRET_KEY" "DATABASE_URL" "UNNAMED_THING")])
            (check-false (member n got) (string-append n " must not reach the server"))))))))

(test-case "a named variable that is not set, and other mistakes, are refused by name"
  (define (problem . kv) (mcp-server-problem (apply hasheq kv)))
  (has? #rx"NOT_SET_ANYWHERE" (problem 'command "x" 'env_from '("NOT_SET_ANYWHERE")))
  (has? #rx"NOT_SET_ANYWHERE" (problem 'url "http://h/" 'token_env "NOT_SET_ANYWHERE"))
  (has? #rx"timeout" (problem 'command "x" 'timeout 0))
  (has? #rx"command" (problem 'name "x"))
  (has? #rx"http" (problem 'url "ftp://h/"))
  (check-false (problem 'command "x"))
  (check-false (problem 'url "https://h/mcp?k=v")))

;; ---- why it failed ------------------------------------------------------------------
(test-case "a program that will not start says why, without the token it was given"
  (with-env '(("MOCK_TOKEN" . "tok-918273"))
    (lambda ()
      (with-servers (list (hasheq 'name "r" 'command "racket" 'args (list (path->string local) "refuse")
                                  'env_from '("MOCK_TOKEN"))
                          (hasheq 'name "none" 'command "no-such-program-here"))
        (lambda (log)
          (has? #rx"exit code 3" log)
          (has? #rx"needs a newer runtime" log)
          (lacks? #rx"tok-918273" log)
          (has? #rx"no program called no-such-program-here" log)
          (check-equal? (hash-ref (status "r") 'status) "failed")
          (has? #rx"newer runtime" (hash-ref (status "r") 'error)))))))

(test-case "a server that needs a login says so, gets the token, and does not leak it"
  (define (guarded msg hs)
    (if (member "Authorization: Bearer good-token" hs)
        (list 200 JSON (ordinary msg) #f)
        (list 401 JSON (hasheq 'error (hasheq 'message (string-join hs " "))) #f)))
  (with-http guarded
    (lambda (url)
      (has? #rx"needs a login token.*401.*token_env" (message (lambda () (mcp-connect-http url))))
      (define bad (message (lambda () (mcp-connect-http url #:token "wrong-token"))))
      (has? #rx"refused the login token" bad)
      (lacks? #rx"wrong-token" bad)
      (with-env '(("GOOD_TOKEN" . "good-token"))
        (lambda ()
          (with-servers (list (hasheq 'name "g" 'url url 'token_env "GOOD_TOKEN"))
            (lambda (log) (check-equal? (call "mcp__g__t") "ok") (lacks? #rx"good-token" log))))))))

(test-case "an error that quotes the token back has it removed"
  (with-http (lambda (msg hs) (list 500 JSON (hasheq 'error (hasheq 'message "bad key s3cr3t-token here")) #f))
    (lambda (url)
      (define m (message (lambda () (mcp-connect-http url #:token "s3cr3t-token"))))
      (has? #rx"HTTP 500.*bad key" m) (lacks? #rx"s3cr3t" m))))

(test-case "a tool that reports failure does not read as a result"
  (with-servers (list (local-entry "f"))
    (lambda (_) (check-equal? (call "mcp__f__fail") "Error: no such file"))))

;; ---- time ----------------------------------------------------------------------------
(test-case "a call past its limit fails on time, over both transports"
  (with-servers (list (local-entry "s" 'timeout 1))
    (lambda (_)
      (check-true (< (seconds (lambda () (has? #rx"did not answer within 1 second" (message (lambda () (call "mcp__s__slow")))))) 2.5))
      ;; the reply that arrives late belongs to nobody, and the server is still usable
      (sleep 2.5)
      (check-regexp-match #rx"^[0-9.]+$" (call "mcp__s__pid"))))
  (with-http (lambda (msg hs) (when (equal? (hash-ref msg 'method) "tools/call") (sleep 20)) (list 200 JSON (ordinary msg) #f))
    (lambda (url)
      (with-servers (list (hasheq 'name "h" 'url url 'timeout 1))
        (lambda (_)
          (check-true (< (seconds (lambda () (has? #rx"did not answer" (message (lambda () (call "mcp__h__t")))))) 2.5)))))))

(test-case "an event stream that stays open after the answer is not waited for"
  (with-http (lambda (msg hs)
               (list 200 '("Content-Type: text/event-stream")
                     (string-append "data: {\"jsonrpc\":\"2.0\",\"method\":\"note\"}\n\nevent: message\ndata: "
                                    (jsexpr->string (ordinary msg)) "\n\n")
                     (and (hash-ref msg 'id #f) #t)))
    (lambda (url)
      (check-true (< (seconds (lambda ()
                                (define c (mcp-connect-http url))
                                (check-equal? (mcp-call-tool c "t" (hasheq)) "ok"))) 5)))))

(test-case "a server that logs a great deal does not block"
  (with-servers (list (local-entry "n" 'timeout 10))
    (lambda (_) (check-equal? (call "mcp__n__noisy") "quiet again"))))

;; ---- reconnecting ---------------------------------------------------------------------
(test-case "a server that stopped is started again on the next call"
  (with-servers (list (local-entry "d"))
    (lambda (_)
      (define before (call "mcp__d__pid"))
      (has? #rx"has stopped.*out of paper" (message (lambda () (call "mcp__d__die"))))
      (check-equal? (hash-ref (status "d") 'status) "down")
      (has? #rx"out of paper" (hash-ref (status "d") 'error))
      ;; The new connection must outlive the request that opened it.
      (define request (make-custodian))
      (define got (box #f))
      (sync (parameterize ([current-custodian request])
              (thread (lambda () (set-box! got (call "mcp__d__pid"))))))
      (custodian-shutdown-all request)
      (check-true (string? (unbox got)))
      (check-not-equal? (unbox got) before "a new process")
      (check-equal? (call "mcp__d__pid") (unbox got) "and it is still the same one")
      (check-equal? (hash-ref (status "d") 'status) "connected"))))

(test-case "an ended HTTP session is renewed, and the refused call is sent once more"
  (define session (box 1)) (define calls (box 0))
  (define (answer msg hs)
    (define sid (format "Mcp-Session-Id: s~a" (unbox session)))
    (cond
      [(equal? (hash-ref msg 'method) "initialize") (list 200 (cons sid JSON) (ordinary msg) #f)]
      [(not (member sid hs)) (list 404 JSON "gone" #f)]
      [else (when (equal? (hash-ref msg 'method) "tools/call") (set-box! calls (add1 (unbox calls))))
            (list 200 JSON (ordinary msg) #f)]))
  (with-http answer
    (lambda (url)
      (with-servers (list (hasheq 'name "w" 'url url))
        (lambda (_)
          (check-equal? (call "mcp__w__t") "ok")
          (set-box! session 2)
          (check-equal? (call "mcp__w__t") "ok")
          (check-equal? (unbox calls) 2 "each call ran once"))))))

(test-case "a call the server may have acted on is not repeated"
  (define calls (box 0))
  (with-http (lambda (msg hs)
               (cond [(equal? (hash-ref msg 'method) "tools/call") (set-box! calls (add1 (unbox calls))) (list 502 JSON "x" #f)]
                     [else (list 200 JSON (ordinary msg) #f)]))
    (lambda (url)
      (with-servers (list (hasheq 'name "o" 'url url))
        (lambda (_) (has? #rx"HTTP 502" (message (lambda () (call "mcp__o__t")))) (check-equal? (unbox calls) 1))))))

(test-case "the query in a server's address is sent"
  (define seen (box ""))
  (with-http (lambda (msg hs) (set-box! seen (car hs)) (list 200 JSON (ordinary msg) #f))
    (lambda (url) (mcp-connect-http (string-append url "?team=a%20b")) (has? #rx"/mcp[?]team=a(%20|[+])b " (unbox seen)))))

;; ---- the size of a result ---------------------------------------------------------------
(test-case "a result past the model's room is cut and says so; a small one is untouched"
  (check-equal? (fit-result "short" 1000) "short")
  (define cut (fit-result (make-string 30000 #\a) 2000))
  (check-true (< (prompt-token-estimate cut) 1100))
  (has? #rx"first 4000 of 30000 characters" cut)
  ;; Japanese costs a token a character, so the same room holds a quarter as much
  (has? #rx"first 1000 of 30000 characters" (fit-result (make-string 30000 #\あ) 2000))
  (check-true (> (string-length (fit-result (make-string 30000 #\a) 0)) 300) "never nothing"))

(test-case "the results of a whole run stay inside the room there was"
  (define room 2000)
  (define total
    (for/fold ([left room] [sum 0] #:result sum) ([_ 6])
      (define n (prompt-token-estimate (fit-result (make-string 30000 #\a) left)))
      (values (max 0 (- left n)) (+ sum n))))
  (check-true (< total (+ room 400)) (format "~a tokens" total))
  (check-true (> (result-room '() "hello") 1000))
  (check-true (< (result-room (list (hasheq 'd (make-string 4000 #\a))) "hello") (- (result-room '() "hello") 900))))
