#lang racket/base
;; test/diana-speech-tests.rkt — where a spoken answer is cut into pieces (VAG-37).
(require rackunit racket/string racket/list "../plugins/diana/speech.rkt")

;; every piece together must say all of the text: nothing dropped, nothing doubled
(define (words s) (string-split (regexp-replace* #px"\\s+" s " ")))
(define (same-words? text pieces)
  (equal? (words text) (words (string-join pieces " "))))

(test-case "an answer of three sentences is three pieces, in order"
  (define t "A shinai is made of four bamboo slats. The slats are held by a leather cap and a string. A tsuba guards the hand from a blow.")
  (define ps (speech-chunks t))
  (check-equal? ps '("A shinai is made of four bamboo slats."
                     "The slats are held by a leather cap and a string."
                     "A tsuba guards the hand from a blow."))
  (check-true (same-words? t ps)))

(test-case "a short sentence is joined to the next, so no piece is a word or two"
  (define ps (speech-chunks "Yes. A match is won by the first player to score two points within the time limit."))
  (check-equal? (length ps) 1)
  (check-equal? (car ps) "Yes. A match is won by the first player to score two points within the time limit."))

(test-case "a short last sentence joins the one before it"
  (define ps (speech-chunks "A match is won by the first player to score two points. That is all."))
  (check-equal? ps '("A match is won by the first player to score two points. That is all.")))

(test-case "abbreviations, initials and decimals do not end a sentence"
  (define t "Rules differ by federation, e.g. the AJKF and the FIK use the same scoring. J. Smith scored 3.5 points in the final round of the day.")
  (define ps (speech-chunks t))
  (check-equal? (length ps) 2)
  (check-true (string-prefix? (cadr ps) "J. Smith scored 3.5 points"))
  (check-true (same-words? t ps)))

(test-case "a closing quote stays with its sentence"
  (define ps (speech-chunks "The referee calls \"ippon\" when a strike is valid! Then the players return to their marks."))
  (check-equal? (car ps) "The referee calls \"ippon\" when a strike is valid!"))

(test-case "Japanese ends at 。 and runs on without a space when joined"
  (define t "竹刀は四本の竹でできています。先革と弦でまとめられています。鍔が手を守ります。")
  (define ps (speech-chunks t))
  ;; each sentence is under the minimum, so they join; no space is inserted
  (check-equal? (string-join ps "") t)
  (check-false (for/or ([p (in-list ps)]) (regexp-match? #rx"。 " p))))

(test-case "Japanese pieces long enough to stand alone stay apart"
  (define a "北辰一刀流は千葉周作によって江戸時代の後期に創始された剣術の流派であり、多くの剣士を育てました。")
  (define b "その教えは目録という段階を通じて門人に伝えられ、現代の剣道にも大きな影響を与えています。")
  (check-equal? (speech-chunks (string-append a b)) (list a b)))

(test-case "a line break ends a piece; blank lines and empty text give nothing extra"
  (check-equal? (speech-chunks "") '())
  (check-equal? (speech-chunks "   \n\n  ") '())
  (define ps (speech-chunks "The first line is a complete thought here\n\nThe second line is another one entirely"))
  (check-equal? ps '("The first line is a complete thought here" "The second line is another one entirely")))

(test-case "a long answer is split, and the first piece is short enough to speak quickly"
  (define t (string-join (for/list ([i 6]) (format "Sentence number ~a explains another rule of the match." i)) " "))
  (define ps (speech-chunks t))
  (check-equal? (length ps) 6)
  (check-true (< (string-length (first ps)) 80))
  (check-true (same-words? t ps)))
