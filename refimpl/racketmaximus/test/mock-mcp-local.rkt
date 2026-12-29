#lang racket/base

;; test/mock-mcp-local.rkt — a stdio MCP server that misbehaves on request, for
;; test/mcp-robust-tests.rkt.   racket test/mock-mcp-local.rkt [refuse]
;;   refuse   print a reason on stderr and exit at once
;; Tools: env (the names of the variables it was given), die, slow, pid, noisy, fail

(require json racket/string)

(when (equal? (current-command-line-arguments) #("refuse"))
  (eprintf "    at frame 1\nSyntaxError: this server needs a newer runtime ~a\n    at frame 2\n"
           (or (getenv "MOCK_TOKEN") ""))
  (exit 3))

(define pid (number->string (current-inexact-milliseconds)))
(define (send id r) (write-json (hasheq 'jsonrpc "2.0" 'id id 'result r)) (newline) (flush-output))
(define (text id s) (send id (hasheq 'content (list (hasheq 'type "text" 'text s)))))

(let loop ()
  (define line (read-line (current-input-port) 'any))
  (unless (eof-object? line)
    (define m (string->jsexpr line))
    (define id (hash-ref m 'id #f))
    (when id
      (case (hash-ref m 'method)
        [("initialize") (send id (hasheq 'protocolVersion "2024-11-05" 'capabilities (hasheq)))]
        [("tools/list") (send id (hasheq 'tools (for/list ([n '("env" "die" "slow" "pid" "noisy" "fail")])
                                                  (hasheq 'name n 'inputSchema (hasheq 'type "object")))))]
        [else
         (case (hash-ref (hash-ref m 'params) 'name)
           [("env") (text id (string-join (map bytes->string/utf-8
                                               (environment-variables-names (current-environment-variables))) " "))]
           [("die") (eprintf "fatal error: out of paper\n") (exit 1)]
           [("slow") (sleep 3) (text id "late")]
           [("pid") (text id pid)]
           [("noisy") (for ([_ 3000]) (eprintf "~a\n" (make-string 100 #\x))) (text id "quiet again")]
           [("fail") (send id (hasheq 'isError #t 'content (list (hasheq 'type "text" 'text "no such file"))))])]))
    (loop)))
