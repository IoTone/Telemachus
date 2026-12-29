#lang racket/base

;; test/mcp-choice-tests.rkt — which of an MCP server's tools are on (#358).
;;   raco test test/mcp-choice-tests.rkt

(require rackunit racket/runtime-path racket/file json
         "db-fixture.rkt" "../domain/authz/authz.rkt"
         "../domain/mcp/choice.rkt" "../domain/mcp/connect.rkt"
         "../domain/agent/registry.rkt" "../domain/agent/run.rkt")

(define-runtime-path local "mock-mcp-local.rkt")
(define (with-server entry-more choose use #:before [before void])
  (define cfg (make-temporary-file "tmx-mcp-~a.json"))
  (define entry (for/fold ([h (hasheq 'name "c" 'command "racket" 'args (list (path->string local)))])
                          ([(k v) (in-hash entry-more)]) (hash-set h k v)))
  (call-with-output-file cfg #:exists 'truncate (lambda (o) (write-json (hasheq 'servers (list entry)) o)))
  (define logged '())
  (if choose
      (connect-mcp-servers! cfg #:choose choose #:before before #:log (lambda (s) (set! logged (cons s logged))))
      (connect-mcp-servers! cfg #:log (lambda (s) (set! logged (cons s logged)))))
  (delete-file cfg)
  (use (car logged)))
(define (srv) (car (mcp-servers)))
(define (on) (hash-ref (srv) 'tools))
(define (users! c) (define-values (u t) (bootstrap! c #:username "alice")) (user-principal c u t))

(test-case "an upgrade keeps what was on; a server added later starts with nothing on"
  (define c (fresh-db)) (users! c)
  (mcp-remember-existing! c '("old"))
  (check-equal? (mcp-tool-choice c "old" #f) '(all . "existing"))
  (mcp-remember-existing! c '("old" "later"))          ; every later start
  (check-equal? (mcp-tool-choice c "later" #f) '(() . "new"))
  (check-equal? (mcp-tool-choice c "old" #f) '(all . "existing")))

(test-case "a fresh instance has nothing to preserve, then or after its first user"
  (define c (fresh-db))
  (mcp-remember-existing! c '("a"))
  (users! c)
  (mcp-remember-existing! c '("a"))
  (check-equal? (mcp-tool-choice c "a" #f) '(() . "new")))

(test-case "the operator's choice wins over the config, and the config over `existing`"
  (define c (fresh-db)) (users! c)
  (mcp-remember-existing! c '("s"))
  (check-equal? (mcp-tool-choice c "s" '("x")) '(("x") . "config"))
  (mcp-choice-set! c "s" '("y"))
  (check-equal? (mcp-tool-choice c "s" '("x")) '(("y") . "operator"))
  (mcp-choice-set! c "s" '())
  (check-equal? (mcp-tool-choice c "s" 'all) '(() . "operator") "none is a choice too")
  (mcp-choice-clear! c "s")
  (check-equal? (mcp-tool-choice c "s" '("x")) '(("x") . "config")))

(test-case "a new server registers nothing, says what to do, and reports what it has"
  (define c (fresh-db)) (users! c)
  (mcp-remember-existing! c '())
  (with-server (hasheq) (lambda (n cfg) (mcp-tool-choice c n cfg))
    (lambda (log)
      (check-true (regexp-match? #rx"0 of 6 tool.*PUT /api/mcp/c/tools" log) log)
      (check-equal? (on) '())
      (check-false (tool-by-name "mcp__c__pid"))
      (check-equal? (length (hash-ref (srv) 'available)) 6)
      (check-equal? (hash-ref (srv) 'status) "connected")
      (define p (car (hash-ref (srv) 'available)))
      (check-false (hash-ref p 'on)) (check-true (> (hash-ref p 'chars) 20)))))

(test-case "a choice applies at once: on is callable, off is gone for everyone"
  (define c (fresh-db)) (define p (users! c))
  (with-server (hasheq 'tools '("pid" "env" "nope")) #f
    (lambda (_)
      (check-equal? (on) '("mcp__c__env" "mcp__c__pid"))
      (check-equal? (hash-ref (srv) 'missing) '("nope") "a typo is reported")
      (define before (dispatch-tool c p "mcp__c__pid" (hasheq)))
      (mcp-choose! "c" '("pid") "operator")
      (check-equal? (on) '("mcp__c__pid"))
      (check-regexp-match #rx"Unknown tool" (dispatch-tool c p "mcp__c__env" (hasheq)))
      (check-equal? (dispatch-tool c p "mcp__c__pid" (hasheq)) before "the server was not restarted")
      (mcp-choose! "c" 'all "operator")
      (check-equal? (length (on)) 6)
      (check-false (mcp-choose! "ghost" 'all "operator")))))

(test-case "a picked tool is offered on a default window, after the core tools; \"all\" is not a pick"
  (define (offered)
    (define schemas (map tool-schema (filter tool-agent? (all-tools))))
    (define-values (kept _out) (fit-tools schemas 7680 #:first (append CORE-TOOLS (mcp-picked-tools))))
    (map tool-schema-name kept))
  ;; built-in tools that fill the window by themselves
  (replace-source-tools! "filler"
    (for/list ([i 10]) (tool (format "filler~a" i)
                             (hasheq 'function (hasheq 'name (format "filler~a" i) 'description (make-string 900 #\x)))
                             #f void "filler" #t)))
  (with-server (hasheq 'tools '("pid")) #f
    (lambda (_)
      (define names (offered))
      (check-true (and (member "mcp__c__pid" names) #t))
      (for ([n CORE-TOOLS]) (check-true (and (member n names) #t) n))
      (check-equal? (length (member "mcp__c__pid" (reverse names))) 5 "after the four core tools")))
  (with-server (hasheq 'tools "all") #f
    (lambda (_) (check-equal? (mcp-picked-tools) '())))
  (replace-source-tools! "filler" '()))

(test-case "a server that stopped keeps its choice when it comes back"
  (with-server (hasheq 'tools '("die" "pid")) #f
    (lambda (_)
      (define (call n) ((tool-handler (tool-by-name n)) #f #f (hasheq)))
      (check-exn exn:fail? (lambda () (call "mcp__c__die")))
      (check-equal? (hash-ref (srv) 'status) "down")
      (call "mcp__c__pid")
      (check-equal? (on) '("mcp__c__die" "mcp__c__pid")))))

(test-case "`tools` that is neither a list of names nor \"all\" is refused"
  (define (problem v) (mcp-server-problem (hasheq 'command "x" 'tools v)))
  (check-regexp-match #rx"`tools` must be" (problem "pid"))
  (check-regexp-match #rx"`tools` must be" (problem '(1)))
  (check-false (problem "all")) (check-false (problem '())))

(test-case "replacing one source's tools leaves the others, under concurrent change"
  (define (t n src) (tool n (hasheq) #f void src #t))
  (define before (length (all-tools)))
  (for-each sync
    (for/list ([i 20])
      (thread (lambda () (for ([k 20])
                           (replace-source-tools! (format "s~a" i) (list (t (format "s~a_~a" i k) (format "s~a" i))))
                           (sleep 0))))))
  (check-equal? (length (all-tools)) (+ before 20))
  (for ([i 20]) (replace-source-tools! (format "s~a" i) '()))
  (check-equal? (length (all-tools)) before))
