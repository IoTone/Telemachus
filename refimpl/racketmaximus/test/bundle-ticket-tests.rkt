#lang racket/base

;; test/bundle-ticket-tests.rkt — the ticket that lets an authenticated plugin page be OPENED
;; (issue #43), now that it is a table rather than a hash in one process.
;;
;; The two defects it was a hash for are the two this file is built around: a ticket minted by one
;; replica must be valid on another, and the store must not grow without bound on an instance that
;; stops minting. Everything else here is behaviour the ticket already had and must keep —
;; short-lived, scoped to one plugin, refused the second it expires, and refused for a token nobody
;; minted.
;;
;; WHAT IS NOT TESTED, because it is not the behaviour: a ticket is NOT single-use. The first
;; navigation carries it in the URL and the response sets it as a cookie scoped to that plugin's
;; bundle, and every stylesheet, script and image the page then loads carries the same ticket — so
;; a ticket that died on first use would serve the page and 401 its assets. The plugin scoping
;; below is the property that stands in its place, and it is the one that is actually load-bearing.
;;
;;   raco test test/bundle-ticket-tests.rkt
;;   DATABASE_URL=postgres://… raco test test/bundle-ticket-tests.rkt

(require rackunit db-kit/portable
         "db-fixture.rkt"
         "../domain/authz/authz.rkt"
         "../server/bundle-tickets.rkt")

;; One operator and one team, which is all a ticket needs: it records who the page is being opened
;; for, and the bundle route has already authenticated the caller by the time it mints one.
(define (seed! conn)
  (define-values (root team)
    (bootstrap! conn #:username "root" #:org-name "Instance" #:org-slug "system"
                #:team-name "Instance" #:team-slug "instance"))
  (user-principal conn root team))

(define (fixture)
  (define conn (fresh-db))
  (values conn (seed! conn)))

(test-case "a ticket minted on one connection is valid on another, which is what a second replica is"
  (define a (fresh-db #:shared 'ticket-replica))
  (define p (seed! a))
  (define b (fresh-db #:shared 'ticket-replica))
  (define t (bundle-ticket-mint! a "rcnt" p))
  (check-true (and (bundle-ticket-valid? b t "rcnt") #t)
              "the replica that did not mint it knows the ticket")
  (check-equal? (car (bundle-ticket-valid? b t "rcnt")) "rcnt")
  (check-equal? (list-ref (bundle-ticket-valid? b t "rcnt") 1) (principal-user-id p)
                "and it carries the principal the page is opened for")
  (close-db! a)
  (close-db! b))

(test-case "an expired ticket is refused, and the refusal does not wait for the sweep"
  (define-values (conn p) (fixture))
  (define t (bundle-ticket-mint! conn "rcnt" p))
  (check-true (and (bundle-ticket-valid? conn t "rcnt") #t))
  ;; aged by hand rather than by sleeping: the sweep is on a minute's clock and the refusal is not
  (query-exec conn "UPDATE bundle_tickets SET expires_epoch = ? WHERE token = ?"
              (- (current-seconds) 1) t)
  (check-false (bundle-ticket-valid? conn t "rcnt") "one second past its expiry is refused")
  (close-db! conn))

(test-case "a ticket opens one plugin's bundle and no other, and an unminted token opens nothing"
  (define-values (conn p) (fixture))
  (define t (bundle-ticket-mint! conn "rcnt" p))
  (check-false (bundle-ticket-valid? conn t "inbox") "another plugin's bundle is refused")
  (check-true (and (bundle-ticket-valid? conn t "rcnt") #t))
  ;; the 401 a stale link or a guessed cookie gets
  (check-false (bundle-ticket-valid? conn "not-a-ticket" "rcnt"))
  (check-false (bundle-ticket-valid? conn #f "rcnt"))
  (close-db! conn))

(test-case "the store does not grow without bound on an instance that stopped minting"
  (define-values (conn p) (fixture))
  (for ([_ (in-range 5)]) (bundle-ticket-mint! conn "rcnt" p))
  (check-equal? (query-value conn "SELECT COUNT(*) FROM bundle_tickets") 5)
  ;; as an instance that stopped minting half an hour ago has it: every row past its expiry, and
  ;; nothing minted since to trigger the sweep the hash used to do
  (query-exec conn "UPDATE bundle_tickets SET expires_epoch = ?" (- (current-seconds) 1))
  (bundle-ticket-sweep! conn)
  (check-equal? (query-value conn "SELECT COUNT(*) FROM bundle_tickets") 0
                "the sweep bounds the table, and it does not need a mint to run")
  ;; and it keeps what is still live, or the sweep would be the outage it exists to prevent
  (define live (bundle-ticket-mint! conn "rcnt" p))
  (bundle-ticket-sweep! conn)
  (check-equal? (query-value conn "SELECT COUNT(*) FROM bundle_tickets") 1)
  (check-true (and (bundle-ticket-valid? conn live "rcnt") #t))
  (close-db! conn))
