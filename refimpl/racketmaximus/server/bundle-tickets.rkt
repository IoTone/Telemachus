#lang racket/base

;; server/bundle-tickets.rkt — the short-lived ticket that lets an authenticated plugin page be
;; OPENED in a browser (issue #43), kept in the DATABASE rather than in this process.
;;
;; IT WAS A `make-hash` IN kit.rkt AND THAT WAS WRONG IN TWO WAYS. A ticket minted by one replica
;; was unknown to the replica that served the next request, so a load-balanced deployment handed a
;; person a 401 on a ticket it had just issued — the one failure the ticket exists to prevent. And
;; the hash was swept only when another ticket was minted, so an instance that stopped minting kept
;; every ticket it had ever issued until the process restarted.
;;
;; A row is the natural home: the platform already has a connection on the request path, the expiry
;; is a column the sweep can index, and two replicas agree by construction. The sweep rides the
;; pool's reaper seam beside the other nine, so it does not depend on anybody minting.
;;
;; WHAT A TICKET IS NOT: it is not single-use, and it cannot be. The first navigation carries it in
;; the URL and the response sets it as a cookie scoped to that plugin's bundle, and every
;; stylesheet, script and image the page then loads carries the same ticket — so a ticket that died
;; on first use would serve the page and 401 its assets. It is short-lived and scoped to ONE
;; plugin, and that is the whole of its protection: 24 random bytes, thirty minutes, one plugin's
;; static files.
;;
;; It lives here rather than in kit.rkt because a unit test must not require kit: requiring that
;; module instantiates the connection pool, and CI's SQLite leg sets DATABASE_URL to the empty
;; string, so a test that needed kit would fail there and nowhere else. `errors.rkt`, `body.rkt`
;; and `startup.rkt` are separate modules for the same reason.

(require db-kit/portable
         "../domain/db/id.rkt"
         (only-in "../domain/authz/authz.rkt" principal-user-id principal-team-id))

(provide BUNDLE-TICKET-SECONDS bundle-ticket-mint! bundle-ticket-valid? bundle-ticket-sweep!)

(define BUNDLE-TICKET-SECONDS (* 30 60))

;; Mint one, bound to (plugin, user, team). `random-token` is the same generator every other
;; credential here uses, and 24 bytes is what makes the ticket unguessable rather than the row.
(define (bundle-ticket-mint! conn plugin p)
  (define t (random-token 24))
  (define now (current-seconds))
  (query-exec conn
              (string-append "INSERT INTO bundle_tickets"
                             " (token, plugin, user_id, team_id, created_epoch, expires_epoch)"
                             " VALUES (?, ?, ?, ?, ?, ?)")
              t plugin (principal-user-id p) (principal-team-id p) now (+ now BUNDLE-TICKET-SECONDS))
  t)

;; → (list plugin user team expiry) for a live ticket of THIS plugin, or #f.
;;
;; The plugin is matched IN THE STATEMENT rather than compared afterwards: a ticket for one
;; plugin's bundle must never open another plugin's, and a caller that had to remember the
;; comparison is a caller that can forget it. An expired row is refused here as well as swept
;; later, because the sweep is on a minute's clock and a ticket must stop working the second it
;; expires rather than the second the sweep runs.
(define (bundle-ticket-valid? conn t plugin)
  (cond
    [(not (string? t)) #f]
    [else
     (define r (query-maybe-row conn
                                (string-append "SELECT plugin, user_id, team_id, expires_epoch"
                                               " FROM bundle_tickets"
                                               " WHERE token = ? AND plugin = ? AND expires_epoch >= ?")
                                t plugin (current-seconds)))
     (and r (vector->list r))]))

;; Delete every row past its expiry. Called from the pool's reaper seam, which is the half of the
;; defect a mint-time sweep could not cover: an instance that stopped minting never swept again.
(define (bundle-ticket-sweep! conn)
  (query-exec conn "DELETE FROM bundle_tickets WHERE expires_epoch < ?" (current-seconds)))
