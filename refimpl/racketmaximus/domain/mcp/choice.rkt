#lang racket/base

;; domain/mcp/choice.rkt — which of a server's tools are on (#358).
;;
;; A server offers whatever it likes and the model's context holds a few, so an
;; operator picks. The answer comes from the first of these that has one:
;;
;;   operator  what was set over PUT /api/mcp/:server/tools
;;   config    `tools` on the server's entry in the config file
;;   existing  the server was configured before this choice existed: all of them
;;   new       none
;;
;; `existing` is what keeps an upgrade from turning anything off. It is written
;; once, by the first start that finds users and no marker; a server that appears
;; later has no row and is new.
;;
;; A choice is 'all or a list of the server's own tool names. It is stored in
;; `instance_settings`, one document per server.

(require db-kit/portable "../settings/settings.rkt")

(provide mcp-tool-choice mcp-remember-existing! mcp-choice-set! mcp-choice-clear!)

(define MARKER "mcp-tools-since")
(define (key name) (string-append "mcp-tools:" name))

(define (row-choice row)
  (define v (hash-ref row 'tools #f))
  (cond [(equal? v "all") 'all]
        [(and (list? v) (andmap string? v)) v]
        [else '()]))                      ; unreadable: off, never everything

;; config-tools: 'all, a list, or #f when the entry says nothing
;; -> (cons choice who)
(define (mcp-tool-choice conn name config-tools)
  (define row (setting-ref conn (key name) #f))
  (define by (and row (hash-ref row 'by #f)))
  (cond
    [(equal? by "operator") (cons (row-choice row) "operator")]
    [config-tools (cons config-tools "config")]
    [(equal? by "existing") (cons (row-choice row) "existing")]
    [else (cons '() "new")]))

;; Called at start with the names in the config, before any choice is read. On an
;; instance with no users there is nothing to preserve, so everything is new.
(define (mcp-remember-existing! conn names)
  (unless (setting-ref conn MARKER #f)
    (when (query-maybe-value conn "SELECT id FROM users LIMIT 1")
      (for ([n (in-list names)] #:unless (setting-ref conn (key n) #f))
        (setting-set! conn (key n) (hasheq 'tools "all" 'by "existing"))))
    (setting-set! conn MARKER (hasheq 'epoch (current-seconds)))))

(define (mcp-choice-set! conn name choice)
  (setting-set! conn (key name) (hasheq 'tools (if (eq? choice 'all) "all" choice) 'by "operator")))

;; Forget the operator's choice. What answers next is the config, or nothing: an
;; `existing` row was replaced by the choice and does not come back.
(define (mcp-choice-clear! conn name) (setting-clear! conn (key name)))
