#lang racket/base

;; domain/ai/prompt-fit.rkt — how many retrieved passages fit the model's window.
;;
;; ONE HOME, TWO ASKERS: Diana's spoken answer over a corpus (VAG-26) and the
;; research answer over bookmarks (#191). Both put numbered passages in front of
;; a model with a 4,096-token default window, and the model server drops what
;; does not fit OLDEST FIRST, so the instructions go and the answer comes back
;; wrong rather than failed (#231). Two copies of the arithmetic would drift on
;; exactly the language that makes it matter.
;;
;; THE ESTIMATE IS PER SCRIPT. English runs near four characters to the token and
;; Japanese near one (CHUNK-2), so a CJK character counts as one token and
;; anything else as a quarter, the rate `extract-window-chars` solves with. It
;; is an estimate, not a tokenizer: there is no tokenizer on this side.
;;
;; No dependencies beyond racket/base, so the knowledge-graph tools, a plugin and
;; a research module can all require it without pulling in each other.

(provide cjk-char? prompt-token-estimate fit-to-window cut-to-tokens)

;; Hiragana, katakana, CJK ideographs, hangul and full-width forms: the scripts
;; that run near one token per character.
(define (cjk-char? c)
  (define n (char->integer c))
  (or (<= #x3040 n #x30FF)      ; hiragana, katakana
      (<= #x3400 n #x9FFF)      ; CJK ideographs
      (<= #xAC00 n #xD7AF)      ; hangul
      (<= #xFF00 n #xFFEF)))    ; full-width forms

(define (prompt-token-estimate s)
  (define cjk (for/sum ([c (in-string s)]) (if (cjk-char? c) 1 0)))
  (+ cjk (quotient (+ (- (string-length s) cjk) 3) 4)))

;; The longest start of `s` that costs at most `n` tokens by the same estimate.
(define (cut-to-tokens s n)
  (define limit (* 4 n))                       ; in quarter tokens
  (let loop ([i 0] [cost 0])
    (cond
      [(= i (string-length s)) s]
      [else
       (define c (+ cost (if (cjk-char? (string-ref s i)) 4 1)))
       (if (> c limit) (substring s 0 i) (loop (add1 i) c))])))

;; `items`  — in the order to keep them (best first).
;; `fixed`  — the tokens the rest of the request already costs: the system
;;            prompt, any history, the reply's room and the wire's overhead.
;; `compose` — the user message for a list of kept items.
;; Keeps items from the front while the estimate still fits `ctx`. The FIRST
;; item is always kept: an answer over the best passage, truncated by the
;; server, is still better than an answer over nothing.
(define (fit-to-window items #:fixed fixed #:compose compose #:context ctx)
  (let loop ([kept '()] [rest items])
    (cond
      [(null? rest) (reverse kept)]
      [else
       (define try (reverse (cons (car rest) kept)))
       (if (or (null? kept) (<= (+ fixed (prompt-token-estimate (compose try))) ctx))
           (loop (cons (car rest) kept) (cdr rest))
           (reverse kept))])))
