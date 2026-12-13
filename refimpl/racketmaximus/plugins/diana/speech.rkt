#lang racket/base

;; plugins/diana/speech.rkt — an answer cut into the pieces it is spoken in.
;;
;; Speaking a whole answer before any of it plays costs more than writing it: on
;; the stage, about 0.8 s to answer and 1 to 1.8 s to synthesise. So the page
;; asks for the FIRST piece to be spoken with the answer and fetches the rest
;; from /speak while that piece plays (VAG-37). This module decides where the
;; pieces end. It is pure, so the rules are tested without a speech engine.
;;
;; A piece ends at a sentence end:
;;   - 。！？ always, with any closing bracket or quote after them;
;;   - . ! ? when whitespace follows, unless the word before is a known
;;     abbreviation or a single capital letter (an initial);
;;   - a line break.
;; A piece shorter than SPEECH-PIECE-MIN characters is joined to the next, so the
;; engine is not asked for one word at a time and the first piece is a sentence a
;; listener can follow. A short last piece joins the one before it.

(require racket/string racket/list)

(provide speech-chunks SPEECH-PIECE-MIN)

(define SPEECH-PIECE-MIN 25)

(define ABBREVIATIONS
  '("e.g" "i.e" "etc" "vs" "mr" "mrs" "ms" "dr" "st" "no" "approx" "cf" "jr" "sr"))

(define (closing? c) (memv c '(#\」 #\』 #\） #\) #\" #\' #\” #\’ #\])))

;; Does the word ending just before index i (the full stop) block a break there?
(define (abbreviation-before? s i)
  (define start
    (let loop ([j i]) (if (and (> j 0) (not (char-whitespace? (string-ref s (sub1 j))))) (loop (sub1 j)) j)))
  (define word (string-downcase (substring s start i)))
  (or (member word ABBREVIATIONS)
      ;; an initial: "J. Smith"
      (and (= (string-length word) 1) (char-alphabetic? (string-ref s start))
           (char-upper-case? (string-ref s start)))))

;; -> the raw sentences, each trimmed, none empty
(define (sentences s)
  (define n (string-length s))
  (let loop ([i 0] [start 0] [acc '()])
    (define (cut end) (let ([piece (string-trim (substring s start end))])
                        (if (string=? piece "") acc (cons piece acc))))
    (cond
      [(>= i n) (reverse (cut n))]
      [else
       (define c (string-ref s i))
       (cond
         [(memv c '(#\newline #\return))
          (loop (add1 i) (add1 i) (cut i))]
         [(memv c '(#\。 #\！ #\？))
          (define end (let skip ([j (add1 i)]) (if (and (< j n) (closing? (string-ref s j))) (skip (add1 j)) j)))
          (loop end end (cut end))]
         [(and (memv c '(#\. #\! #\?))
               (let ([end (let skip ([j (add1 i)]) (if (and (< j n) (closing? (string-ref s j))) (skip (add1 j)) j))])
                 (and (< end n) (char-whitespace? (string-ref s end))
                      (not (and (char=? c #\.) (abbreviation-before? s i)))
                      end)))
          => (lambda (end) (loop end end (cut end)))]
         [else (loop (add1 i) start acc)])])))

(define (join a b)
  ;; Japanese runs on without a space; anything else gets one
  (if (and (positive? (string-length a))
           (memv (string-ref a (sub1 (string-length a))) '(#\。 #\！ #\？ #\」 #\』 #\）)))
      (string-append a b)
      (string-append a " " b)))

;; (speech-chunks text) -> list of strings, in order, which together say all of
;; `text`. Empty text gives '().
(define (speech-chunks text)
  (define ss (sentences (if (string? text) text "")))
  ;; join forward: a piece too short to stand alone takes the next one with it
  (define forward
    (let loop ([ss ss] [acc '()])
      (cond
        [(null? ss) (reverse acc)]
        [(and (< (string-length (car ss)) SPEECH-PIECE-MIN) (pair? (cdr ss)))
         (loop (cons (join (car ss) (cadr ss)) (cddr ss)) acc)]
        [else (loop (cdr ss) (cons (car ss) acc))])))
  ;; a short LAST piece joins the one before it
  (if (and (>= (length forward) 2) (< (string-length (last forward)) SPEECH-PIECE-MIN))
      (let ([n (length forward)])
        (append (take forward (- n 2)) (list (join (list-ref forward (- n 2)) (last forward)))))
      forward))
