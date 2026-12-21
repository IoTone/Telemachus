#lang racket/base

;; plugins/browser-worker/main.rkt — nothing on the server side, on purpose.
;;
;; The whole plugin is its PUBLIC page, landing/ (served at
;; /beta/bundle/browser-worker/). The page holds no data and asks for no
;; session: the Bench tab runs on the device and shows its numbers to whoever
;; ran it, and the Worker tab speaks the existing worker wire
;; (/api/workers/claim, heartbeat, complete, release, state) with a worker
;; token the operator pastes in, held in memory for the life of the tab.
;; So the server needs no route, no tool and no table for it (VAG-17: "nothing
;; new is needed on the server but the page").
;;
;; What the plugin DOES change is the policy its page is served under: the
;; manifest's `"csp": "models"` (surface/csp.rkt), because the runtimes and the
;; weights load from a CDN and Hugging Face. That is the one decision here, and
;; it is the platform's list of hosts, not this plugin's.

(provide tools)
(define tools '())
