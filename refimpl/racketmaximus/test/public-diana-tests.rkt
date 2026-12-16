#lang racket/base
;; test/public-diana-tests.rkt — the public door's own rules, with no model.
;;   raco test test/public-diana-tests.rkt
;;
;; What a stranger's question can reach is `ask-corpus` plus two narrowings
;; (the row's prefix, never a private document), and that half needs an
;; embedder and a chat model, so it is driven over HTTP against a staged
;; instance (test/diana-smoke.py). This file pins the rules that decide whether
;; the door answers at all: the slug, the two throttles, who owns a slug, and
;; that a publisher who leaves the team takes the door with them.
(require rackunit db-kit/portable db-kit/migrate
         "../domain/db/migrations.rkt"
         "db-fixture.rkt"
         "../domain/authz/authz.rkt"
         (prefix-in pd: "../plugins/public-diana/main.rkt"))

(define (fresh)
  (define conn (fresh-db #:migrate? #f))
  (migrate! conn all-migrations)
  (for ([m (in-list pd:migrations)]) (for ([sql (in-list (cdr m))]) (query-exec conn sql)))
  conn)

(define (args slug [body (hasheq)]) (hasheq 'params (hasheq 'slug slug) 'body body))

(test-case "a slug is a short lower-case name, because it is a public URL and a limiter key"
  (for ([ok (list "pickleball" "pb-2026" "ab")]) (check-true (pd:slug-ok? ok) ok))
  (for ([bad (list "a" "Pickleball" "1ball" "pick ball" "pick/ball" "pick_ball" (make-string 41 #\a) #f 7)])
    (check-false (pd:slug-ok? bad) (format "~s" bad))))

(test-case "the address throttle refuses the 21st question in the window, and another address is unaffected"
  (define now 1000000)
  (for ([i (in-range pd:IP-MAX)]) (check-true (pd:throttle! "10.0.0.1" "t-ip" #:now now)))
  (check-exn #rx"too many questions from this address" (lambda () (pd:throttle! "10.0.0.1" "t-ip" #:now now)))
  (check-true (pd:throttle! "10.0.0.2" "t-ip" #:now now))
  ;; the window passes and the address is allowed again
  (check-true (pd:throttle! "10.0.0.1" "t-ip" #:now (+ now pd:WINDOW 1))))

(test-case "the corpus throttle bounds a crowd that no single address would trip"
  (define now 2000000)
  (for ([i (in-range pd:CORPUS-MAX)]) (pd:throttle! (format "10.1.~a.~a" (quotient i 250) (modulo i 250)) "t-crowd" #:now now))
  (check-exn #rx"answering too many questions" (lambda () (pd:throttle! "10.9.9.9" "t-crowd" #:now now))))

(test-case "a slug belongs to the team that published it; a publisher who leaves closes the door"
  (define conn (fresh))
  (define-values (uid tid) (bootstrap! conn #:username "alice"))
  (define pa (user-principal conn uid tid))
  (define r (pd:publish conn pa (args "pickleball" (hasheq 'prefix "pickleball" 'title "Pickleball"))))
  (check-equal? (hash-ref r 'prefix) "pickleball/")
  (check-equal? (vector-ref (pd:published conn "pickleball") 2) "pickleball/")
  ;; another team cannot take it over
  (define other (create-team! conn #:name "Other" #:slug "other"))
  (define carol (create-user! conn #:username "carol" #:password "pw-fixture-1"))
  (add-member! conn #:team other #:user carol #:role "owner")
  (check-exn #rx"taken" (lambda () (pd:publish conn (user-principal conn carol other) (args "pickleball" (hasheq 'prefix "x")))))
  (check-exn #rx"no published corpus" (lambda () (pd:unpublish conn (user-principal conn carol other) (args "pickleball"))))
  ;; paused: not published, by the same answer
  (pd:publish conn pa (args "pickleball" (hasheq 'prefix "pickleball" 'active #f)))
  (check-false (pd:published conn "pickleball"))
  (pd:publish conn pa (args "pickleball" (hasheq 'prefix "pickleball")))
  (check-true (and (pd:published conn "pickleball") #t))
  ;; the publisher leaves the team: the door closes with no write to the corpus row
  (query-exec conn "UPDATE memberships SET status = 'inactive' WHERE user_id = ? AND team_id = ?" uid tid)
  (check-false (pd:published conn "pickleball") "a publisher who left still answers strangers")
  (close-db! conn))

(test-case "publishing and unpublishing are audited against the team whose documents they are"
  (define conn (fresh))
  (define-values (uid tid) (bootstrap! conn #:username "alice"))
  (define pa (user-principal conn uid tid))
  (pd:publish conn pa (args "rules" (hasheq 'prefix "rules")))
  (pd:unpublish conn pa (args "rules"))
  (check-equal? (query-list conn "SELECT action FROM audit_log WHERE team_id = ? AND resource_type = 'diana_corpus' ORDER BY at_us" tid)
                '("diana.corpus.published" "diana.corpus.unpublished"))
  (check-false (pd:published conn "rules"))
  (close-db! conn))

;; ---- the rest of an answer, kept for its own listener (VAG-38) ---------------------
;; The public door speaks later pieces only from what it kept, never from text a
;; caller sends, so these are the whole of what makes /speak safe to leave public.

(define REFUSED #rx"that piece of the answer is not available")
(define (take tok n ip now)
  (call-with-values (lambda () (pd:take-piece! tok n ip #:now now)) list))

(test-case "each kept piece is spoken once, in any order, and the answer is forgotten after its last"
  (define now 3000000)
  (define before (pd:rest-pending))
  (define tok (pd:stash-rest! "kendo" "10.9.0.1" "jf_alpha" '("二つ目。" "三つ目。") #:now now))
  (check-regexp-match #px"^[0-9a-f]{32}$" tok)
  (check-equal? (pd:rest-pending) (add1 before))
  (check-equal? (take tok 1 "10.9.0.1" now) '("kendo" "三つ目。" "jf_alpha"))
  (check-exn REFUSED (lambda () (take tok 1 "10.9.0.1" now)) "a piece is spoken once")
  (check-equal? (take tok 0 "10.9.0.1" now) '("kendo" "二つ目。" "jf_alpha"))
  (check-equal? (pd:rest-pending) before "an answer whose pieces are all spoken is gone"))

(test-case "another address, an unknown token, a bad number and a late request are one refusal, and spend nothing"
  (define now 4000000)
  (define tok (pd:stash-rest! "kendo" "10.9.0.2" #f '("only piece.") #:now now))
  (check-exn REFUSED (lambda () (take tok 0 "10.9.0.3" now)) "another address")
  (check-exn REFUSED (lambda () (take (make-string 32 #\0) 0 "10.9.0.2" now)) "an unknown token")
  (check-exn REFUSED (lambda () (take tok 1 "10.9.0.2" now)) "past the last piece")
  (for ([n (list -1 0.5 "0" #f)]) (check-exn REFUSED (lambda () (take tok n "10.9.0.2" now)) (format "~s" n)))
  (check-exn REFUSED (lambda () (take #f 0 "10.9.0.2" now)) "no token")
  ;; none of those refusals used the piece up
  (check-equal? (take tok 0 "10.9.0.2" now) '("kendo" "only piece." #f))
  (define late (pd:stash-rest! "kendo" "10.9.0.2" #f '("too late.") #:now now))
  (check-exn REFUSED (lambda () (take late 0 "10.9.0.2" (+ now pd:REST-TTL))) "expired"))
