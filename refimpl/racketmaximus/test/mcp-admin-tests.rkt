#lang racket/base

;; test/mcp-admin-tests.rkt — the MCP servers screen (#358): its text and its safety.
;; What the page does is driven in a browser by test/e2e/demo-validate.mjs.
;;   raco test test/mcp-admin-tests.rkt

(require rackunit racket/file racket/string racket/list racket/runtime-path json
         (prefix-in p: "../plugins/mcp-admin/main.rkt"))
(define-runtime-path dir "../plugins/mcp-admin/bundle")
(define (text f) (file->string (build-path dir f)))
(define strings (string->jsexpr (text "strings.json")))
(define en (hash-ref strings 'en)) (define ja (hash-ref strings 'ja))
(define code (string-join (filter (lambda (l) (not (regexp-match? #px"^\\s*//" l)))
                                  (string-split (text "app.js") "\n")) "\n"))
(define html (text "index.html"))
(define (holes s) (sort (remove-duplicates (regexp-match* #rx"{[a-z]+}" s)) string<?))

(test-case "both languages say the same things, with the same values in them"
  (check-equal? (sort (hash-keys en) symbol<?) (sort (hash-keys ja) symbol<?))
  (for ([(k v) (in-hash en)])
    (check-equal? (holes v) (holes (hash-ref ja k)) (format "~a" k))
    (check-false (string=? (string-trim (hash-ref ja k)) ""))))

(test-case "every string asked for exists, and every string is asked for"
  (define asked
    (remove-duplicates
     (append (map cadr (regexp-match* #px"data-t=\"(\\w+)\"" html #:match-select values))
             (map cadr (regexp-match* #px"\\bt\\('(\\w+)'" code #:match-select values))
             (map cadr (regexp-match* #px"\\bbutton\\('(\\w+)'" code #:match-select values))
             '("s_connected" "s_down" "s_failed" "s_off" "turnon" "turnoff"))))
  (for ([k asked] #:unless (equal? k "s_")) (check-true (hash-has-key? en (string->symbol k)) k))
  (for ([k (hash-keys en)]) (check-true (and (member (symbol->string k) asked) #t) (format "nothing uses ~a" k))))

(test-case "another server's text cannot become markup"
  (check-false (regexp-match? #rx"innerHTML|outerHTML|insertAdjacentHTML|document[.]write|eval[(]" code)))

(test-case "the page carries nothing the strict bundle policy would block"
  (check-equal? (length (regexp-match* #rx"<script" html)) 1)
  (check-false (regexp-match? #rx"<style|style=| on[a-z]+=\"|https?://[^d]" html)))

(test-case "the plugin adds no tool, and no route of its own"
  (check-equal? p:tools '())
  (check-exn exn:fail? (lambda () (dynamic-require (build-path dir 'up "main.rkt") 'routes))))
