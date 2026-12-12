#lang racket/base

;; domain/kg/guidance.rkt — a team's own words to the knowledge-graph extractor (RG-39).
;;
;; A team whose documents are about one subject knows which entities and predicates matter in
;; it: a kendo club wants schools, techniques, grades and federations, and `founded_by` and
;; `held_at`. Measured on the kendo corpus with qwen2.5:7b, adding that text to the prompt took
;; the relations kept from 9 to 13 over six documents. A bigger model was not the lever: 14b
;; kept fewer and took four times as long.
;;
;; The text is APPENDED to the platform's prompt, never put in its place (`extract-system` in
;; kg-tools.rkt), so it steers what the model reaches for and cannot change what the validator
;; accepts. It is a team setting beside the model roles, in `instance_settings`, so it needs no
;; migration and a team with none behaves exactly as before.
;;
;; It is bounded because it is spent on every window: the window size is solved with the
;; guidance counted at a token a character, so a long text makes each window smaller.

(require racket/string
         "../settings/settings.rkt")

(provide kg-guidance-get kg-guidance-set! kg-guidance-report KG-GUIDANCE-MAX)

(define KG-GUIDANCE-MAX 2000)

(define (guidance-key team) (string-append "kg-guidance:" team))

;; -> the team's guidance, "" when it has none. A stored document of the wrong shape reads as
;; none: this is a hint to a model, and the extraction must not fail over it.
(define (kg-guidance-get conn team)
  (define doc (setting-ref conn (guidance-key team) (hasheq)))
  (define t (and (hash? doc) (hash-ref doc 'text #f)))
  (if (string? t) t ""))

(define (kg-guidance-report conn team)
  (hasheq 'text (kg-guidance-get conn team) 'max KG-GUIDANCE-MAX))

;; A control character is refused rather than stripped, `tags-clean`'s rule: stripping stores a
;; different text from the one somebody wrote. A newline and a tab are text.
(define (control? c)
  (and (char<? c #\space) (not (memv c '(#\newline #\tab #\return)))))

;; -> the report. An empty text clears the setting. Raises a user error on a value that is not a
;; string, is too long, or carries a control character.
(define (kg-guidance-set! conn team text)
  (unless (string? text)
    (raise-user-error 'kg-guidance "text must be a string"))
  (define t (string-trim text))
  (when (> (string-length t) KG-GUIDANCE-MAX)
    (raise-user-error 'kg-guidance "the guidance is ~a characters; the limit is ~a"
                      (string-length t) KG-GUIDANCE-MAX))
  (when (for/or ([c (in-string t)]) (control? c))
    (raise-user-error 'kg-guidance "the guidance may not contain control characters"))
  (if (string=? t "")
      (setting-clear! conn (guidance-key team))
      (setting-set! conn (guidance-key team) (hasheq 'text t)))
  (kg-guidance-report conn team))
