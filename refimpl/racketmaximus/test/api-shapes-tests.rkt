#lang racket/base

;; test/api-shapes-tests.rkt — the query options and shapes the route table declares
;; (#227): that the options are the ones handlers read, and that the checker works.
;; That an ANSWER matches its shape is checked by the HTTP suites, which run the server
;; with TMACH_CHECK_RESPONSES.   raco test test/api-shapes-tests.rkt

(require rackunit racket/list racket/string racket/file racket/runtime-path
         "../server/routes.rkt" "../server/shapes.rkt" "../server/body.rkt")
(define-runtime-path server-dir "../server")

;; ---- the query options, both ways -------------------------------------------------------
;; By reading the source: a name is `query-param req 'x`, or one of the few local helpers
;; that take a name. A handler reaches a helper by calling it with `req`.
(define source
  (string-join
   (for/list ([f (in-directory server-dir)] #:when (regexp-match? #rx"[.]rkt$" (path->string f))
                                            #:unless (regexp-match? #rx"/(compiled|routes.rkt)" (path->string f)))
     (string-join (filter (lambda (l) (not (regexp-match? #px"^\\s*;" l))) (file->lines f)) "\n"))
   "\n"))
(define defs
  (let ([at (append (regexp-match-positions* #px"(?m:^\\(define \\(([^\\s()]+))" source #:match-select cadr)
                    (list (cons (string-length source) (string-length source))))])
    (for/hash ([a (in-list at)] [b (in-list (cdr at))])
      (values (substring source (car a) (cdr a)) (substring source (car a) (car b))))))
(define (all rx s) (map cadr (regexp-match* rx s #:match-select values)))
(define (reads body [depth 0])
  (remove-duplicates
   (append (all #px"query-params? req ['\"]([a-z_]+)" body)
           (all #px"\\((?:flag\\? req|num|f|opt) ['\"]([a-z_]+)" (if (regexp-match? #rx"query-param req [kn]|flag[?] req" body) body ""))
           (if (= depth 2) '()
               (append* (for/list ([w (remove-duplicates (all #px"\\(([^\\s()]+) req[\\s)]" body))]
                                   #:unless (member w '("with-auth" "with-mt" "read-json-body")) #:when (hash-ref defs w #f))
                          (reads (hash-ref defs w) (add1 depth))))))))
(define handlers
  (for/hash ([m (regexp-match* #px"'([\\w-]+) (ep-[\\w-]+)" source #:match-select values)]) (values (cadr m) (caddr m))))

(test-case "every query option a handler reads is described, and none that it does not"
  (define found 0)
  (for ([r (in-list ROUTES)])
    (define body (hash-ref defs (hash-ref handlers (symbol->string (rt-handler r)) "") #f))
    (define declared (map car (rt-query r)))
    (when body
      (define actual (reads body))
      (set! found (+ found (length actual)))
      (check-equal? (sort declared string<?) (sort actual string<?) (format "~a ~a" (rt-method r) (rt-path r)))))
  (check-true (> found 70) (format "the reader found ~a options; it has stopped reading" found)))

(test-case "every shape named exists, and every one that exists is used"
  (define used (append* (for/list ([r (in-list ROUTES)] #:when (rt-returns r)) (shape-refs (cadr (rt-returns r))))))
  (check-equal? (sort (remove-duplicates used) string<?) (sort (hash-keys SHAPES) string<?)))

(test-case "a body is JSON, or it is raw, and only a request that sends one describes one"
  (for ([r (in-list ROUTES)])
    (check-false (and (rt-body r) (rt-raw r)) (rt-path r))
    (when (or (rt-body r) (rt-raw r)) (check-true (and (member (rt-method r) '("POST" "PUT" "PATCH")) #t) (rt-path r)))))

;; ---- the checker ------------------------------------------------------------------------
(define S (shape "id n:integer|null tags?:[string] owner?:Member kind:string|[integer]" 'n "A count"))
(define good (hasheq 'id "a" 'n 'null 'kind "x"))
(test-case "a shape accepts what it describes, and more fields besides"
  (check-equal? (shape-problems S good) '())
  (check-equal? (shape-problems S (hash-set* good 'extra 1 'tags '("a") 'kind '(1 2) 'n 4)) '())
  (check-equal? (hash-ref (hash-ref (hash-ref S 'properties) 'n) 'description) "A count"))
(test-case "and names the path of what it does not"
  (define (p v) (string-join (shape-problems S v) "; "))
  (check-regexp-match #rx"missing required field 'id'" (p (hash-remove good 'id)))
  (check-regexp-match #rx"[$][.]n: expected integer or null, got string" (p (hash-set good 'n "4")))
  (check-regexp-match #rx"[$][.]tags\\[1\\]: expected string" (p (hash-set good 'tags '("a" 2))))
  (check-regexp-match #rx"[$][.]owner: missing required field 'username'" (p (hash-set good 'owner (hasheq 'user_id "u" 'role "r" 'email_verified #t 'email_pending #f))))
  (check-regexp-match #rx"[$][.]kind" (p (hash-set good 'kind 5)))
  (check-equal? (length (shape-problems S '())) 1))
(test-case "a closed object still refuses a field it does not know"
  (define closed (hasheq 'type "object" 'properties (hasheq 'a (hasheq 'type "string")) 'required '() 'additionalProperties #f))
  (check-equal? (body-problems closed #"{\"a\":\"x\"}") '())
  (check-regexp-match #rx"unexpected field 'b'" (car (body-problems closed #"{\"b\":1}"))))
(test-case "a mistake in a shape is caught where it is written"
  (check-exn #rx"no such type" (lambda () (shape "a:strng")))
  (check-exn #rx"not a field" (lambda () (shape "a" 'b "text")))
  (check-exn #rx"no shape called" (lambda () (shape-refs (shape "a:Nope")))))
