#lang racket/base

;; #128 job 2: operator-facing variables are read through ONE accessor,
;; which tries TMACH_<name> and falls back to TELEMACHUS_<name>.
(require (only-in "../../config.rkt" tmach-env))

;; domain/exec/pull.rkt — pull-model executors (slice 66, PULL-1…8): inference
;; hosts that come to the work.
;;
;; A pull executor is a row in `executors` plus a WORKER TOKEN — an API token
;; whose only scope is jobs:execute, bound to the row. The host runs a loop:
;;
;;   claim  → the next queued REMOTE job its capabilities satisfy, offered only if
;;            its executor is instance-wide or belongs to the job's team's org
;;   heartbeat, or the lease expires and the job goes back to the queue
;;   complete / fail  → accepted only from the current lease holder
;;
;; Nothing new lives above the scheduler: the job is the same row an in-process
;; worker would claim, with the same per-team cap, quota admission and cancel.
;; A job kind registered `#:remote? #t` has no in-process handler and is never
;; claimed by the pool; the first one is `infer.chat` — the exact wire run-chat
;; speaks — so every model-using tool works unchanged when its chat is routed to
;; a pull executor (run-chat enqueues an infer.chat sub-job and waits, PULL-5).

(require db-kit/portable
         racket/string racket/list
         json
         "../db/id.rkt"
         (only-in "../ai/requestlog.rkt" model-request-record!)
         "../authz/authz.rkt"
         "../sched/scheduler.rkt"
         (only-in "../ai/content.rkt" content->text)
         (only-in "../repo/repo.rkt" repo-open repo-get repo-put! repo-inherit! repo-derivations)
         (only-in "../repo/extract.rkt" extract-text)
         (only-in "../audit/reads.rkt" read-context with-read-context)
         (only-in "../../config.rkt" max-upload-bytes)
         racket/port net/base64
         (only-in "../authz/secretbox.rkt" secret-wrap secret-unwrap)
         "federation.rkt"
         "../db/nulls.rkt")

(provide executor-create! executor-list executor-retire! executor-by-token executor-by-name executor-by-id
         load-push-executors!
         worker-claim! worker-heartbeat! worker-complete! worker-fail! worker-release! reap-leases!
         worker-document worker-derive! worker-report-state! executor-set-admin-state!
         executor-can-run?
         rotate-worker-token! worker-token-status worker-token-seconds
         WORKER-TOKEN-OVERLAP WORKER-ROTATE-MIN-AGE
         LEASE-SECONDS MAX-ATTEMPTS STALE-AFTER WORKER-STATES
         FLEET-EXECUTOR fleet-request? fleet-can-run?
         fleet-default-executor fleet-default-enabled?
         MAX-RELEASES RELEASE-BACKOFF
         pull-dispatch!)

;; #173: "any host that can run this", where an executor NAME goes.
;;
;; The spelling is collision-proof BY THE GRAMMAR THAT ALREADY EXISTS rather
;; than by a rule somebody has to remember: `executor-create!` holds a name to
;; ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$, which cannot contain `@`. A reserved
;; ordinary word would have the defect RED-24 had to design around, where a
;; member of a list of real names collides invisibly with a real one.
(define FLEET-EXECUTOR "@fleet")
(define (fleet-request? name) (equal? name FLEET-EXECUTOR))

(define LEASE-SECONDS 120)      ; a worker heartbeats every LEASE/3
(define MAX-ATTEMPTS 3)         ; lease expiries before the job fails for good
(define STALE-AFTER (* 3 LEASE-SECONDS))
(define (now) (current-seconds))

;; What a worker may say about itself (issue #58). A CLOSED vocabulary, like
;; EXTRACT-REASONS and REVIEW-VERDICTS: an operator console switches on these,
;; so a worker inventing a fifth would arrive as a state nothing can explain.
;;
;;   ready   — polling, with capacity for another job
;;   busy    — alive and at its own capacity; do not read the silence as a fault
;;   paused  — alive and deliberately NOT taking work (an operator drained it)
;;
;; `draining` was considered and left out: the job rows already say what a
;; paused worker is still finishing, so it would be a state the database can
;; already answer.
(define WORKER-STATES '("ready" "busy" "paused"))

;; Why a worker is handing a job back (issue #61). A CLOSED vocabulary, like
;; WORKER-STATES and EXTRACT-REASONS — an operator surface switches on these.
;;
;;   busy         it took the job and has no capacity after all (out of VRAM)
;;   unsupported  it cannot run THIS payload, though it matched the kind
;;   shutdown     it is going away: a drain, a maintenance stop, a Ctrl-C
;;
;; Anything else collapses to `other` rather than being refused. The RELEASE is
;; the request here, and the reason rides along with it, so failing the call
;; over a cosmetic field would leave the worker holding a job it has already
;; said it cannot run — strictly worse than recording "other". That is the same
;; asymmetry PULL-11f drew between the state endpoint and the claim, and the
;; same collapse EXTRACT-REASONS makes for an unknown extractor reason.
(define RELEASE-REASONS '("busy" "unsupported" "shutdown" "other"))

;; What bounds a release LOOP. The attempt counter is deliberately untouched by a
;; release, so it cannot be what stops one: a worker that claims and releases in
;; a tight loop would spin the job through the queue for ever.
;;
;;   RELEASE-BACKOFF  the releasing executor is not offered THIS job again until
;;                    the horizon passes. Only that executor — every other worker
;;                    may take it at once, so one bad box cannot delay a healthy
;;                    fleet, which a global hold would have done.
;;   MAX-RELEASES     past this the release FAILS the job instead, naming the
;;                    hosts that let it go. A job no worker will run needs a
;;                    person, and saying so beats recycling it silently.
(define RELEASE-BACKOFF 30)
;; RAISED FROM 10 TO 60 on 2026-11-01. A release is blameless: the worker hands the job back because
;; it cannot serve it (usually its model is loading or restarting) and the job stays claimable by every
;; other host at once. Ten releases at the 30 s cool-off is five minutes, which a single model restart
;; already spends, and on dev1 three document reads failed with "no executor would run it: released 10
;; times (last by workstation-worker-2: busy)" while the model they needed was being restarted for
;; reasons that had nothing to do with the job. Sixty releases is half an hour of "no host can take
;; this", long enough for a fleet to come back, and a job no host will EVER run still ends as a
;; failure rather than cycling for ever.
(define MAX-RELEASES 60)

;; What an operator may intend for a host (FLEET-3). Two values, because the
;; question is binary: is this box in rotation or not. `retired` is deliberately
;; NOT one of them — retiring revokes the worker token and is irreversible, and
;; the whole point of draining is that it is neither.
(define ADMIN-STATES '("active" "drained"))

;; ---- the worker token's lifetime (issue #60) --------------------------------------
;; A worker token was `ttl 'never` on purpose: the session timeouts are not
;; applied to machine credentials (SESS-1), because idling one out is a silent
;; outage. The cost was the one credential this platform issues that never
;; expires, held by a box in somebody else's rack.
;;
;; Expiry alone would only move the outage: at the horizon every worker stops at
;; once. So expiry comes WITH an overlap — two live tokens per executor for a
;; window, the new one minted before the old lapses, which is what makes an
;; unattended rotation possible.
;;
;; IT IS OFF UNLESS CONFIGURED, and that is the retention rule's call (DEL-9): a
;; real default here means an upgrade silently starts expiring credentials on
;; every instance, including the third-party workers that cannot rotate
;; themselves. 90 days is the recommendation, written in the configuration
;; reference, not the shipped value. An unparseable or non-positive value falls
;; back to "never" rather than to 0 — which would expire a token as it was
;; minted, taking every executor on the instance down on the next deploy.
(define (worker-token-seconds)
  (define t (let ([v (tmach-env "WORKER_TOKEN_DAYS")]) (and v (string-trim v))))
  (cond
    [(or (not t) (string=? t "") (string-ci=? t "never")) #f]
    [else (define n (string->number t))
          (and (real? n) (> n 0) (inexact->exact (floor (* n 86400))))]))

;; How long the OLD token keeps working after a rotation. A constant, not a knob:
;; the platform tells a worker to rotate a third of its token's life before the
;; horizon, so the overlap is not what a healthy worker depends on — it is the
;; margin for a host that rotated and then restarted before it had persisted the
;; new token. A longer window would only extend the life of a credential that is
;; being retired, which is the opposite of the point.
(define WORKER-TOKEN-OVERLAP 3600)

;; A worker may not rotate twice inside this window. A buggy loop would
;; otherwise mint a token per poll; at most two are ever live, so the damage is
;; rows rather than authority, but a credential churning once a second is not a
;; state an operator should have to read an audit log to discover. The OPERATOR
;; plane passes 0: rotating a token you believe is leaked must never be refused
;; because something already rotated it.
(define WORKER-ROTATE-MIN-AGE 300)

;; When the platform starts asking for a rotation: a third of the token's life
;; before it expires, which leaves a worker checking hourly many chances. There
;; is no floor at a day, deliberately — a short TTL is how this gets tested, and
;; a floor would make a 10-minute token un-rotatable and so silently fatal.
(define (renew-window ttl) (max 60 (quotient ttl 3)))

;; ---- executors --------------------------------------------------------------------
;; a push executor's key is sealed at rest like the other replayable secrets
;; (issue #19); it is read back only by the rewrap CLI and a future push caller
(define (executor-context id) (string-append "executors.secret_key:" id))
(define (executor-secret conn id)
  (let ([v (query-maybe-value conn "SELECT secret_key FROM executors WHERE id = ?" id)])
    (and v (not (sql-null? v)) (secret-unwrap (executor-context id) v))))

;; Every worker call is a sign of life, and may carry a state. A call that names
;; no state leaves the stored one ALONE rather than overwriting it with a guess:
;; a worker written against the old wire must keep reading as "never reported",
;; not flip to `ready` on each poll.
(define (touch-executor! conn ex [state #f] #:kinds [kinds '()] #:models [models '()])
  (cond
    [state
     (query-exec conn "UPDATE executors SET last_seen_at = ?, worker_state = ?, state_epoch = ? WHERE id = ?"
                 (now) state (now) (hash-ref ex 'id))]
    [else
     (query-exec conn "UPDATE executors SET last_seen_at = ? WHERE id = ?" (now) (hash-ref ex 'id))])
  (observe-capabilities! conn ex kinds models))

;; What a worker DECLARES on a claim is the live capability record; what the
;; operator typed at create time is an intention (FLEET-2). They were not the
;; same field, so `executors.capabilities` was usually `{}` while the worker was
;; telling us its kinds and models on every poll — and a fleet view asking "can
;; anything here run this job" had nothing true to read. The claim's declaration
;; is merged into the SAME document LAY-9 reads for `tools` and `json_schema`,
;; rather than a second place to look.
;;
;; An EMPTY declaration leaves the stored one alone: a worker that names no
;; models means "any", not "none", and overwriting on silence is the mistake
;; PULL-11d avoided for `worker_state`. The write is skipped when nothing
;; changed, because this runs on every poll.
(define (observe-capabilities! conn ex kinds models)
  (define have (let ([c (hash-ref ex 'capabilities (hasheq))]) (if (hash? c) c (hasheq))))
  (define want
    (let* ([h have]
           [h (if (null? kinds) h (hash-set h 'kinds kinds))]
           [h (if (null? models) h (hash-set h 'models models))])
      h))
  (unless (equal? want have)
    (query-exec conn "UPDATE executors SET capabilities = ? WHERE id = ?"
                (jsexpr->string want) (hash-ref ex 'id))))

;; Can THIS executor, declaring these kinds and models, run THIS job?
;;
;; The CAPABILITY half of the claim's decision and nothing else: no concurrency
;; cap, no budget, no conditional UPDATE. One policy, two askers — `worker-claim!`
;; asks it to decide, and the fleet report asks it to explain (the shape QUOTA-3
;; settled for the admission seam, for the same reason: two implementations of one
;; rule drift, and here the drift would tell an operator to go and buy a machine
;; they already have).
;;
;; `kinds` empty means "any", which is what the claim has always meant by an
;; absent declaration — not "none". `models` is stricter: a job that names a
;; model needs that model in the list, so an empty `models` cannot run it. A job
;; that names no model matches any host.
(define (executor-can-run? conn ex #:kinds kinds #:models models #:kind kind #:team team
                           #:requirements [req (hasheq)])
  (define want-model (let ([m (hash-ref req 'model #f)]) (and (string? m) m)))
  (define want-exec (let ([e (hash-ref req 'executor #f)]) (and (string? e) e)))
  (and ;; the operator's intent is part of "can this box run it" (FLEET-3): a
       ;; drained host is an answer to nothing, and a fleet report that counted
       ;; it as one would say the queue can drain when nothing will touch it.
       (not (equal? (hash-ref ex 'admin_state "active") "drained"))
       (and (member kind (remote-kinds)) #t)
       (or (null? kinds) (and (member kind kinds) #t))
       (or (not want-model) (and (member want-model models) #t))
       (or (not want-exec) (equal? want-exec (hash-ref ex 'name)))
       ;; the org gate: an org-bound executor never sees another company's job
       (let ([eorg (hash-ref ex 'org_id)])
         (or (eq? eorg 'null) (equal? eorg (team-org conn team))))))

;; #173: could ANY live host run this, if it were asked? The fast-refusal half
;; of a fleet request.
;;
;; A pinned call waits for its host because the caller named it — that wait is
;; the caller's own doing. "Any host" with nothing live that matches is
;; different: there is no host to wait for, and waiting the full WAIT-SECONDS
;; for a queue that will never move is the worst answer available. So the
;; capability question is asked BEFORE the job row is written.
;;
;; What it does NOT do is refuse when every matching host is merely busy or
;; PAUSED. A paused host may be ready in fifteen seconds (that is what the
;; readiness gate does when a card is hot), and refusing a request because the
;; fleet is briefly standing down would make the feature flap. Nothing-can-run
;; is a refusal; nothing-free-yet is a queue. The same line #172 drew between
;; `unclaimable` and `held_by_paused`.
;;
;; It asks `executor-can-run?`, the predicate the claim itself decides with, so
;; a refusal here can never disagree with what a worker would have taken.
;; The rows are read here rather than through `executor-list`, which takes a
;; PRINCIPAL and filters by the caller's org. This question is asked from
;; `pull-dispatch!`, which has a team and no principal — and the org gate is
;; already inside `executor-can-run?`, where it belongs.
(define (fleet-can-run? conn #:kind kind #:team team #:requirements [req (hasheq)]
                        #:ready-only? [ready-only? #f])
  (for/or ([r (in-list (query-rows conn (string-append ESELECT " WHERE mode = 'pull' AND status <> 'retired'")))])
    (define ex (row->executor r))
    (and (equal? (hash-ref ex 'status) "active")
         ;; #175: one walk and one rule, with a keyword that says WHICH question
         ;; is being asked. A second copy of the matching loop is
         ;; `executor-can-run?`'s drift, which is the whole reason that predicate
         ;; was extracted in the first place. `paused` is the test rather than
         ;; "is it ready", because a worker that has never reported a state — a
         ;; third-party one, or one not yet seen — has none, and withholding the
         ;; default from it would withhold it from most of the fleet.
         (or (not ready-only?)
             (not (equal? (hash-ref ex 'worker_state #f) "paused")))
         (executor-can-run? conn ex
           #:kinds (caps-of ex 'kinds) #:models (caps-of ex 'models)
           #:kind kind #:team team #:requirements req))))

;; ---- #175: the fleet as the DEFAULT for a chat nobody routed -------------------
;;
;; #173 made `@fleet` REACHABLE and deliberately did not flip the default, because
;; an outright flip would change where every existing single-box instance runs its
;; chat. This is the flip, and what makes it safe is that it is a FALL-BACK rather
;; than a redirection: on an instance with no pull workers nothing matches, the
;; answer is #f, and the call runs exactly where it ran before. So the behaviour
;; only changes where a fleet exists — which is precisely where #175 wants it to.
;;
;; THE PLATFORM'S OWN CHOICE FALLS BACK; THE CALLER'S REQUEST IS HONOURED OR
;; REFUSED. That one line settles both of this slice's awkward cases and it is why
;; this is a separate predicate rather than `fleet-can-run?` with a new caller:
;;
;;   - A caller who NAMES `@fleet` and whose fleet is entirely PAUSED gets a
;;     queue, because they asked for the fleet and a paused host may be ready in
;;     fifteen seconds (fleet-can-run?'s own argument, #172's line). A DEFAULT
;;     that queued there would make an interactive chat wait up to WAIT-SECONDS
;;     where the local model would have answered in two — so the default asks the
;;     stricter question, `#:ready-only? #t`, and declines.
;;   - An explicit request the sensitivity policy refuses is a 403 that names the
;;     policy (RED-24). A default the policy would refuse must simply not be
;;     taken. It cannot arise on `POST /api/ai/chat` — a free prompt carries no
;;     document, which RED-24 puts outside the policy entirely — so there is no
;;     check here, deliberately, rather than a guard that cannot bite. The day
;;     this default is extended to a tool that carries a document, that guard is
;;     the thing to add, and it belongs here.
;;
;; The knob is INSTANCE-WIDE and #173's note said a per-team default was the
;; shape, so this contradicts it on purpose. What a TEAM chooses between
;; executors is a model ROLE and that already exists (roles.rkt, KG-7/LOC-5);
;; what this answers is whether this DEPLOYMENT's fleet serves interactive chat,
;; which is a property of its topology, like TMACH_MULTITENANT. And a per-team
;; setting with no route to set it would be #113's shape — a stored value nothing
;; can write — so the team tier arrives with the route, when somebody wants one.
(define (fleet-default-enabled?)
  (define v (tmach-env "FLEET_DEFAULT"))
  ;; default ON, and an unparseable value falls back to the DEFAULT rather than
  ;; to off — the rule every default-bearing knob in this tree follows.
  (not (and v (member (string-downcase (string-trim v)) '("0" "no" "off" "false")) #t)))

;; -> "@fleet" when an unrouted chat should go to the fleet, else #f for the
;; local model. Asked with no model requirement: the caller named no executor, so
;; it has named no model either, and a worker answers with the first model it
;; declared (pull-dispatch!'s own rule).
(define (fleet-default-executor conn team)
  (and (fleet-default-enabled?)
       (fleet-can-run? conn #:kind "infer.chat" #:team team #:ready-only? #t)
       FLEET-EXECUTOR))


;; the declared list, as the claim recorded it (LAY-9's capability document)
(define (caps-of ex key)
  (define caps (hash-ref ex 'capabilities (hasheq)))
  (define v (and (hash? caps) (hash-ref caps key '())))
  (if (list? v) (filter string? v) '()))

;; the one channel a worker with NO job can use. A paused host is the case the
;; claim loop cannot report: it has stopped claiming, and it holds no job to
;; heartbeat, so without this it would simply go stale — which is the gap this
;; whole issue is about.
(define (worker-report-state! conn ex state)
  (unless (member state WORKER-STATES)
    (raise-user-error 'workers (string-append "state must be one of " (string-join WORKER-STATES ", "))))
  (touch-executor! conn ex state)
  state)

(define ESELECT
  (string-append "SELECT id, org_id, name, mode, url, model, capabilities, token_id, status, last_seen_at, created_at, created_by, "
                 "worker_state, state_epoch, admin_state, prev_token_id "
                 "FROM executors"))

(define (row->executor r)
  (define seen (let ([v (vector-ref r 9)]) (and (not (sql-null? v)) v)))
  ;; health is DERIVED: a pull worker that has not been heard from is stale
  (define status (cond [(equal? (vector-ref r 8) "retired") "retired"]
                       [(not (equal? (vector-ref r 3) "pull")) "active"]
                       [(not seen) "never-seen"]
                       [(> (- (now) seen) STALE-AFTER) "stale"]
                       [else "active"]))
  ;; What the worker SAID (issue #58), kept as its own key beside the derived
  ;; liveness rather than folded into `status`: the two answer different
  ;; questions and a paused host is alive and refusing. Nothing that switches on
  ;; `status` changes behaviour.
  ;;
  ;; A state is reported only while the row is otherwise live. A worker that
  ;; said `ready` an hour ago and then vanished is STALE, and repeating its last
  ;; word would be a claim nothing stands behind — the rule QUOTA-3 settled for
  ;; a held job's reason, where the key is ABSENT rather than guessed.
  (define said (let ([v (vector-ref r 12)]) (and (not (sql-null? v)) (member v WORKER-STATES) v)))
  (define fresh? (member status '("active")))
  ;; `source` is "db" on every row here, so a client reading GET /api/executors
  ;; sees the same field on every entry — the config-file entries say "config".
  (hasheq 'source "db"
          'id (vector-ref r 0) 'org_id (nz (vector-ref r 1)) 'name (vector-ref r 2) 'mode (vector-ref r 3)
          'url (nz (vector-ref r 4)) 'model (nz (vector-ref r 5))
          'capabilities (with-handlers ([exn:fail? (lambda (_) (hasheq))])
                          (let ([j (string->jsexpr (vector-ref r 6))]) (if (hash? j) j (hasheq))))
          'token_id (nz (vector-ref r 7))
          ;; issue #60: the previous worker token, still live for the overlap
          ;; window after a rotation. Reported beside `token_id` because the
          ;; two slots are the whole mechanism — an operator asking why an old
          ;; credential still works should be able to see that it is the one
          ;; being retired, not a second credential nobody tracked.
          'prev_token_id (nz (vector-ref r 15))
          'status status
          'worker_state (if (and said fresh?) said 'null)
          'state_at (let ([v (vector-ref r 13)]) (if (or (sql-null? v) (not (and said fresh?))) 'null v))
          ;; The operator's INTENT, and unlike `worker_state` it is NOT withdrawn
          ;; when the row goes stale: a drained box that has gone quiet is still
          ;; drained, and it is still drained when it comes back. This is a
          ;; standing instruction, not a reading — the opposite case to PULL-11e,
          ;; where the thing withdrawn was a claim the worker could no longer
          ;; stand behind. NULL reads as `active`, so nothing backfilled changes.
          'admin_state (let ([v (vector-ref r 14)])
                         (if (and (not (sql-null? v)) (member v ADMIN-STATES)) v "active"))
          'last_seen_at (or seen 'null) 'created_at (format "~a" (vector-ref r 10))
          'created_by (nz (vector-ref r 11))))

;; -> (values executor worker-token-or-#f). A pull executor's token is returned
;; ONCE, here; it is an API token scoped jobs:execute, and its lifetime is
;; `worker-token-seconds` — thirty days unless the operator sets one, and `never`
;; only when `executor-create!` is asked for that explicitly. It is NOT "a token
;; that never expires": this comment said so, and the comment was the only place
;; in the tree that did (docs/ops/configuration.md is the operator's record).
(define (executor-create! conn p #:name name #:mode [mode "pull"] #:org [org-id #f]
                          #:url [url #f] #:model [model #f] #:key [key #f]
                          #:capabilities [caps (hasheq)])
  (unless (and (string? name) (regexp-match? #px"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$" name))
    (raise-user-error 'executors "name must be 1-64 letters, digits, dots, dashes or underscores"))
  (unless (member mode '("pull" "push")) (raise-user-error 'executors "mode must be pull or push"))
  (when (and (equal? mode "push") (not (string? url))) (raise-user-error 'executors "a push executor needs a url"))
  (when (query-maybe-value conn "SELECT id FROM executors WHERE name = ? AND status <> 'retired'" name)
    (raise-user-error 'executors "an executor named ~a already exists" name))
  ;; executors.json owns its names. Registering over one would resolve differently
  ;; before and after a restart, since the file is re-read at boot and this is not.
  (when (eq? (executor-source name) 'config)
    (raise-user-error 'executors
                      "executors.json already defines an executor named ~a; pick another name or remove it from the file"
                      name))
  (define id (new-id))
  (define-values (raw tid)
    (if (equal? mode "pull")
        (issue-token! conn #:user (principal-user-id p) #:team (principal-team-id p)
                      #:name (string-append "worker:" name) #:scopes '("jobs:execute")
                      ;; issue #60: `never` unless the instance asked for a
                      ;; lifetime. NOT #f — that is issue-token!'s "the default
                      ;; for this kind", which is 30 days, so a forgotten knob
                      ;; would silently expire every worker on the instance.
                      #:ttl (or (worker-token-seconds) 'never) #:kind WORKER-KIND)
        (values #f #f)))
  (query-exec conn
    (string-append "INSERT INTO executors (id, org_id, name, mode, url, model, secret_key, capabilities, token_id, created_by) "
                   "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
    id (or org-id sql-null) name mode (or url sql-null) (or model sql-null)
    (if key (secret-wrap (executor-context id) key) sql-null)
    (jsexpr->string caps) (or tid sql-null) (principal-user-id p))
  (when (equal? mode "push")
    (register-executor! name #:url url #:model (or model "local") #:key key #:source 'db #:caps caps))
  (audit! conn #:action "executor.create" #:actor-type "user" #:actor-id (principal-user-id p)
          #:resource-type "executor" #:resource-id id
          #:meta (jsexpr->string (hasheq 'name name 'mode mode 'org_id (or org-id 'null))))
  (values (row->executor (query-row conn (string-append ESELECT " WHERE id = ?") id)) raw))

;; Put every live PUSH row back into the in-memory registry. Without this a push
;; executor created through the API worked until the process restarted and then
;; silently stopped being a backend — `executor-known?` still said it existed and
;; the chat response still reported its name. Called once at boot, after
;; connect-executors!, so executors.json keeps its names.
;;
;; A row whose sealed key will not open is SKIPPED and reported rather than
;; raised: one unopenable executor must not stop the instance from starting, and
;; an operator who rotated TELEMACHUS_SECRET_KEY needs to be told which.
;; -> (values loaded-names skipped-count)
(define (load-push-executors! conn #:log [log void])
  (define rows (query-rows conn (string-append ESELECT " WHERE mode = 'push' AND status <> 'retired' ORDER BY name")))
  (for/fold ([loaded '()] [skipped 0]) ([r (in-list rows)])
    (define e (row->executor r))
    (define name (hash-ref e 'name))
    (define url (hash-ref e 'url))
    (cond
      [(eq? (executor-source name) 'config)
       (log (format "~a — SKIPPED: executors.json already defines this name" name))
       (values loaded (add1 skipped))]
      [(not (string? url))
       (log (format "~a — SKIPPED: a push executor needs a url" name))
       (values loaded (add1 skipped))]
      [else
       (define key
         (with-handlers ([exn:fail? (lambda (_) 'unopenable)])
           (executor-secret conn (hash-ref e 'id))))
       (cond
         [(eq? key 'unopenable)
          (log (format "~a — SKIPPED: its stored key could not be unsealed (did TMACH_SECRET_KEY change?)" name))
          (values loaded (add1 skipped))]
         [else
          (register-executor! name #:url url
                              #:model (let ([m (hash-ref e 'model)]) (if (string? m) m "local"))
                              #:key key #:source 'db
                              ;; LAY-9: the same capability document the claim
                              ;; matcher reads also says whether this backend can
                              ;; do tool calls or honour a JSON schema
                              #:caps (let ([c (hash-ref e 'capabilities (hasheq))])
                                       (if (hash? c) c (hasheq))))
          (values (cons name loaded) skipped)])])))

;; every executor the caller may see: the operator sees all; an org principal
;; its own org's and the instance-wide ones
;; Take a host out of rotation, or put it back (FLEET-3). Reversible and
;; non-destructive: the token lives, the worker keeps polling and heartbeating,
;; so a drained box stays VISIBLY alive instead of looking like one that died.
;;
;; A job it already holds is left alone. Draining says "start nothing new", and
;; killing work in flight is what cancel is for — an operator who meant that has
;; `POST /api/jobs/<id>/cancel` and should have to say so.
(define (executor-set-admin-state! conn p id state)
  (unless (member state ADMIN-STATES)
    (raise-user-error 'executors (string-append "state must be one of " (string-join ADMIN-STATES ", "))))
  (define r (query-maybe-row conn (string-append ESELECT " WHERE id = ?") id))
  (and r
       (let ([e (row->executor r)])
         (cond
           [(equal? (hash-ref e 'status) "retired") 'retired]
           [else
            (query-exec conn "UPDATE executors SET admin_state = ? WHERE id = ?" state id)
            (audit! conn #:action (if (equal? state "drained") "executor.drain" "executor.resume")
                    #:actor-type "user" #:actor-id (principal-user-id p)
                    #:resource-type "executor" #:resource-id id
                    #:meta (jsexpr->string (hasheq 'name (hash-ref e 'name) 'admin_state state)))
            (row->executor (query-row conn (string-append ESELECT " WHERE id = ?") id))]))))

(define (executor-list conn p)
  (define rows (query-rows conn (string-append ESELECT " ORDER BY created_at, name")))
  (define org (principal-org-id p))
  (for/list ([r (in-list rows)]
             #:when (or (principal-is-operator p)
                        (sql-null? (vector-ref r 1))
                        (equal? (vector-ref r 1) org)))
    (row->executor r)))

(define (executor-retire! conn p id)
  (define r (query-maybe-row conn (string-append ESELECT " WHERE id = ?") id))
  (and r
       (let ([e (row->executor r)])
         (unless (or (principal-is-operator p) (equal? (hash-ref e 'org_id) (principal-org-id p)))
           (raise (exn:fail:forbidden "forbidden: instance:manage" (current-continuation-marks) "instance:manage")))
         (query-exec conn "UPDATE executors SET status = 'retired' WHERE id = ?" id)
         ;; a push executor serves out of the in-memory registry, so the row alone
         ;; would leave it taking traffic until the next restart
         (when (equal? (hash-ref e 'mode) "push") (unregister-executor! (hash-ref e 'name)))
         ;; BOTH slots (issue #60): a retire that left the previous token alive
         ;; would leave a live jobs:execute credential for a host the operator
         ;; has just taken away.
         (for ([k (in-list '(token_id prev_token_id))])
           (when (string? (hash-ref e k))
             (query-exec conn "UPDATE api_tokens SET status = 'revoked' WHERE id = ?" (hash-ref e k))))
         ;; a job this host holds goes back to the queue right away
         (query-exec conn (string-append "UPDATE jobs SET status = 'queued', executor_id = NULL, lease_until = NULL, "
                                         "claim_token = NULL WHERE executor_id = ? AND status = 'running'") id)
         (audit! conn #:action "executor.retire" #:actor-type "user" #:actor-id (principal-user-id p)
                 #:resource-type "executor" #:resource-id id)
         #t)))

;; Either slot resolves (issue #60): during the overlap a host may still be
;; holding the token it is replacing, and refusing it there would turn the
;; rotation into exactly the outage the overlap exists to prevent. `resolve-token`
;; has already refused an EXPIRED row before this is reached, so the overlap's
;; end is enforced by the token's own expiry and not by a second rule here.
(define (executor-by-token conn token-id)
  (define r (query-maybe-row conn (string-append ESELECT " WHERE (token_id = ? OR prev_token_id = ?) AND status <> 'retired'")
                             token-id token-id))
  (and r (row->executor r)))

(define (executor-by-id conn id)
  (define r (query-maybe-row conn (string-append ESELECT " WHERE id = ? AND status <> 'retired'") id))
  (and r (row->executor r)))

(define (executor-by-name conn name)
  (define r (query-maybe-row conn (string-append ESELECT " WHERE name = ? AND status <> 'retired'") name))
  (and r (row->executor r)))

;; ---- rotating a worker token (issue #60) -----------------------------------------
;; The expiry's other half. Two askers, one implementation:
;;
;;   the WORKER itself, through POST /api/workers/token — the case that makes an
;;     expiry survivable without a person. It holds a valid credential, so it may
;;     trade it for the next one; the reference worker does this when the platform
;;     tells it to, and persists the result before using it.
;;   the OPERATOR, through POST /api/executors/:id/rotate-token — for a
;;     third-party worker that cannot rotate itself, and for a token believed
;;     leaked. It passes #:min-age 0: a rotation somebody asked for on purpose is
;;     never refused because something rotated recently.
;;
;; The new token inherits the OLD ROW's user, team and scopes, not the caller's.
;; Rotation replaces a credential; it must not quietly re-attribute it to the
;; operator who happened to press the button, or the next audit entry about that
;; host would name the wrong person and `can?` would answer about the wrong team.
;;
;; -> a raw token string, or a symbol: 'not-pull, 'no-token, 'too-soon.
(define (rotate-worker-token! conn ex #:actor-id [actor-id #f] #:actor-type [actor-type "user"]
                              #:min-age [min-age 0])
  (define id (hash-ref ex 'id))
  (define cur (hash-ref ex 'token_id))
  (cond
    [(not (equal? (hash-ref ex 'mode) "pull")) 'not-pull]
    [(not (string? cur)) 'no-token]
    [else
     (define r (query-maybe-row conn "SELECT user_id, team_id, name, created_epoch FROM api_tokens WHERE id = ?" cur))
     (cond
       [(not r) 'no-token]
       ;; The minimum interval NEVER refuses a rotation the platform asked for.
       ;; It bounds an UNSOLICITED loop — a worker misreading its own clock, or a
       ;; retry storm — and a floor that could refuse the renewal the platform is
       ;; requesting would be a scheduled outage with a rate limiter in front of
       ;; it. Found by the smoke: a short test lifetime puts a token inside its
       ;; renewal window while it is still younger than the floor, and the
       ;; reference worker was told to rotate and then refused.
       [(and (> min-age 0)
             (not (hash-ref (worker-token-status conn ex) 'rotate))
             (let ([ce (vector-ref r 3)])
               (and (not (sql-null? ce))
                    (< (- (now) (if (number? ce) ce (or (string->number (format "~a" ce)) 0))) min-age))))
        'too-soon]
       [else
        (define ttl (worker-token-seconds))
        (define-values (raw tid)
          (issue-token! conn #:user (vector-ref r 0) #:team (vector-ref r 1)
                        #:name (let ([n (vector-ref r 2)])
                                 (if (sql-null? n) (string-append "worker:" (hash-ref ex 'name)) n))
                        #:scopes '("jobs:execute") #:ttl (or ttl 'never) #:kind WORKER-KIND))
        ;; The third token retires IMMEDIATELY. Two slots is the contract: a
        ;; host that rotates twice before it finishes deploying has told us the
        ;; oldest credential is not the one in use, and keeping it would make
        ;; "how many live tokens does this executor have" unanswerable.
        (define older (hash-ref ex 'prev_token_id))
        (when (string? older)
          (query-exec conn "UPDATE api_tokens SET status = 'revoked' WHERE id = ?" older))
        ;; The outgoing token keeps working for the overlap — SHORTENED to it,
        ;; never extended: a token with a year left does not get a year more of
        ;; life because it was replaced, and one already inside the window keeps
        ;; the earlier of the two horizons.
        (define horizon (+ (now) WORKER-TOKEN-OVERLAP))
        (define have (let ([v (query-maybe-value conn "SELECT expires_at FROM api_tokens WHERE id = ?" cur)])
                       (and v (not (sql-null? v)) (string->number (format "~a" v)))))
        (query-exec conn "UPDATE api_tokens SET expires_at = ? WHERE id = ?"
                    (number->string (if (and have (< have horizon)) have horizon)) cur)
        (query-exec conn "UPDATE executors SET token_id = ?, prev_token_id = ? WHERE id = ?" tid cur id)
        ;; #:team-id is the TOKEN's team — the fifth appearance of this shape
        ;; (QUOTA-3's rule): `audit-list` filters `WHERE team_id = ?`, so an
        ;; entry written without one is in the log and invisible to everybody
        ;; who would look. The smoke is what caught it, again.
        (audit! conn #:action "executor.token.rotate" #:actor-type actor-type #:actor-id actor-id
                #:team-id (vector-ref r 1)
                #:resource-type "executor" #:resource-id id
                ;; the token IDS, never a prefix of either: the id is what the
                ;; token listing already shows and the raw token is the one
                ;; thing this platform never writes down twice
                #:meta (jsexpr->string (hasheq 'name (hash-ref ex 'name)
                                               'token_id tid 'previous_token_id cur
                                               'overlap_seconds WORKER-TOKEN-OVERLAP
                                               'expires_at (if ttl (+ (now) ttl) 'null))))
        raw])]))

;; What a worker needs to know about its own credential, and the ONE channel it
;; learns it through (GET /api/workers/token). Deliberately not a field riding on
;; the claim: an idle worker's claim answers 204, which carries no body, so the
;; case that most needs telling — a host with no work whose token is about to
;; lapse — is the one a claim field cannot reach.
;;
;; `rotate` is the platform's answer, not the worker's own arithmetic: one
;; boolean means every worker in every language takes the same decision, and the
;; window can be changed here without re-deploying a fleet.
(define (worker-token-status conn ex)
  (define cur (hash-ref ex 'token_id))
  (define exp (and (string? cur)
                   (let ([v (query-maybe-value conn "SELECT expires_at FROM api_tokens WHERE id = ?" cur)])
                     (and v (not (sql-null? v)) (string->number (format "~a" v))))))
  (define ttl (worker-token-seconds))
  ;; With no TTL configured but a finite expiry on the row — the knob was set,
  ;; a token was minted, the knob was turned off again — the window falls back to
  ;; the overlap. The row's horizon is real whatever the knob says now, and a
  ;; worker that is never told to rotate before it stops at one is the outage
  ;; this whole slice is about.
  (define window (if ttl (renew-window ttl) WORKER-TOKEN-OVERLAP))
  (hasheq 'expires_at (or exp 'null)
          'rotate (and exp (<= (- exp (now)) window) #t)
          'overlap_seconds WORKER-TOKEN-OVERLAP
          'ttl_seconds (or ttl 'null)))

;; ---- the worker protocol ------------------------------------------------------------
(define claim-lock (make-semaphore 1))

;; the next queued REMOTE job this worker can run, or #f. Atomic under the lock,
;; like the pool's claim; the same per-team cap and quota admission apply (a
;; sub-job spawned inside an admitted parent is exempt from the cap — its parent
;; holds the slot). Offered only inside the executor's org, or anywhere for an
;; instance-wide executor.
(define (worker-claim! conn ex #:kinds [kinds '()] #:models [models '()] #:state [state #f])
  (call-with-semaphore claim-lock
    (lambda ()
      (touch-executor! conn ex state #:kinds kinds #:models models)
      ;; issue #54: this used to take the oldest 64 queued jobs of ANY kind and
      ;; then filter in Racket, so a worker whose jobs sat behind 64 in-process
      ;; ones saw an empty queue and polled forever against work it could have
      ;; run. The kind filter belongs in the WHERE clause: the window then holds
      ;; only candidates, and the limit bounds the scan rather than the answer.
      ;; A drained host is heard from and offered nothing (FLEET-3). The touch
      ;; above happens FIRST and on purpose: the worker keeps polling, so it
      ;; keeps being seen, and the operator watches a live box that is taking
      ;; nothing rather than one that has gone stale. Returning no work is also
      ;; the answer the existing wire already has a meaning for — 204 — so a
      ;; third-party worker needs no change to be drainable.
      ;;
      ;; `executor-can-run?` below refuses a drained executor too, and is the
      ;; AUTHORITATIVE check — this one is the same answer reached without
      ;; touching the queue at all. Do not remove either: the predicate is what
      ;; keeps the fleet report honest, and this is what keeps a drained fleet's
      ;; polling free.
      (define want-kinds
        (if (equal? (hash-ref ex 'admin_state "active") "drained")
            '()
            (let ([rk (remote-kinds)])
              (if (null? kinds) rk (filter (lambda (k) (member k rk)) kinds)))))
      ;; A job THIS executor just released is not offered back to it until the
      ;; cool-off passes (issue #61) — and the test is in the WHERE clause, not
      ;; in Racket, for issue #54's reason: filtering after the LIMIT bounds the
      ;; answer instead of the scan, and a worker whose releases fill the window
      ;; would see an empty queue it had just emptied itself.
      ;;
      ;; Every OTHER worker may take it immediately, which is why the cool-off
      ;; names the releaser rather than holding the job: one box short of VRAM
      ;; must not stall a fleet that has capacity.
      (define candidates
        (if (null? want-kinds)
            '()                      ; this worker declares nothing we run remotely
            (apply query-rows conn
                   (string-append "SELECT id, team_id, kind, requirements, parent_job_id FROM jobs "
                                  "WHERE status = 'queued' AND kind IN ("
                                  (string-join (make-list (length want-kinds) "?") ",")
                                  ") AND (release_after IS NULL OR release_after <= ? "
                                  "       OR released_by IS NULL OR released_by <> ?) "
                                  "ORDER BY priority DESC, created_at ASC LIMIT 64")
                   (append want-kinds (list (now) (hash-ref ex 'id))))))
      ;; #185: ONE hold per team per poll, not one per candidate.
      ;;
      ;; The window above is `LIMIT 64` and the comment says the limit bounds the
      ;; scan rather than the answer — true of the SQL and false of the loop that
      ;; follows it, which asked `team-hold` once per CANDIDATE. While the team
      ;; is under its cap candidate 1 wins and the loop stops, so the cost was
      ;; invisible; once the team is AT its cap every candidate is rejected and
      ;; the poll runs 64 COUNT(*)s and 64 quota checks to return nothing. The
      ;; default cap is 2, so that is the ordinary state of a busy team.
      ;;
      ;; Measured at a 20,000-row queue: 2.3 ms under the cap, 60.4 ms at it, and
      ;; 1.9 SECONDS for a round of thirty workers through the one claim
      ;; semaphore. `job-waiting`'s own comment has said why since QUOTA-3 — "the
      ;; answer is a property of the team, not of the job" — and this was the one
      ;; caller that did it per row, in the hottest path there is.
      ;;
      ;; The AUDIT entry is deduped per team too. QUOTA-3's dedup asks the audit
      ;; log whether this window already has an entry, which is itself a query,
      ;; so firing it per candidate was 64 of those as well.
      ;;
      ;; A CONCURRENCY hold now reaches `on-hold` where before only a quota one
      ;; did, and that writes nothing: `note-deferred!` returns early unless the
      ;; reason is "quota". Stated because it is a seam contract widening rather
      ;; than a behaviour change, and a test double for `on-hold` will see the
      ;; extra call.
      (define hold-for (make-hold-cache conn))
      (define announced (make-hash))
      (for/or ([r (in-list candidates)])
        (define id (vector-ref r 0)) (define team (vector-ref r 1)) (define kind (vector-ref r 2))
        (define req (with-handlers ([exn:fail? (lambda (_) (hasheq))])
                      (let ([j (string->jsexpr (vector-ref r 3))]) (if (hash? j) j (hasheq)))))
        (define sub? (not (sql-null? (vector-ref r 4))))
        ;; the capability half, shared with the fleet report so the two cannot
        ;; disagree about what this box can run (FLEET-2). The kind is already
        ;; guaranteed by the IN clause above; asking again costs nothing and
        ;; keeps the rule in one place.
        (and (executor-can-run? conn ex #:kinds kinds #:models models
                                #:kind kind #:team team #:requirements req)
             ;; LIVE-IN, not `status='running'`: a job being canceled still has a
             ;; worker on it and still spends the team's budget (SCHED-8).
             ;; The cap and the quota gate are ONE question and one answer now:
             ;; `team-hold` already asks the cap first and the budget second, in
             ;; that order and for QUOTA-3's reason (a team at both is told about
             ;; the one that clears on its own). Asking the cap here by hand was
             ;; a second copy of the arithmetic as well as a second COUNT(*).
             ;;
             ;; A sub-job is cap-exempt at claim, which `#:sub?` is for: two
             ;; parents at cap 2 would otherwise each wait on a sub-job nothing
             ;; could claim.
             (let ([hold (hold-for team sub?)])
               (cond
                 [hold
                  ;; recorded once per team per poll (issue #55) — a worker that
                  ;; polls an over-budget team's queue for ever otherwise looks
                  ;; like a queue with no work in it
                  (unless (hash-ref announced team #f)
                    (hash-set! announced team #t)
                    ((scheduler-on-hold) conn team id hold))
                  #f]
                 [else #t]))
             ;; the same conditional claim the pool makes: the update names the
             ;; row it expects and is believed only when RETURNING hands one back,
             ;; so two workers scanning the same queue never both get this job.
             (let* ([lease (+ (now) LEASE-SECONDS)]
                    [token (claim-job! conn id #:lease lease #:executor (hash-ref ex 'id))])
               (and token
                    (let ([row (query-row conn "SELECT id, kind, payload, team_id, attempt FROM jobs WHERE id = ?" id)])
                      ;; claim_token fences this attempt (issue #24): the worker sends
                      ;; it back on every heartbeat and on the result, so a previous
                      ;; attempt that is still alive cannot complete this one — not
                      ;; even when the same executor re-claimed it.
                      ;; `attempt` and `max_attempts` so a worker can tell it is on
                      ;; its LAST try (issue #54): a job that will not be re-queued
                      ;; deserves a different decision from one that will — retry a
                      ;; flaky model call now, or fail loudly with the reason, and
                      ;; do not spend an hour on something about to be retried
                      ;; anyway. `attempt` is 1 on a first claim (the column default).
                      (hasheq 'id (vector-ref row 0) 'kind (vector-ref row 1)
                              ;; UNSEALED before it goes on the wire (#83 r2). A
                              ;; worker holds no key and could not decrypt; the
                              ;; protection is of the database — a dump, a replica,
                              ;; a snapshot — exactly as #19's claim is narrow about
                              ;; defending a dump and not a host. The wire is
                              ;; unchanged, so a third-party worker needs no change.
                              'payload (with-handlers ([exn:fail? (lambda (_) (hasheq))])
                                         (string->jsexpr (unseal-payload (vector-ref row 0) (vector-ref row 2))))
                              'claim_token token
                              'attempt (vector-ref row 4) 'max_attempts MAX-ATTEMPTS
                              'lease_until lease 'lease_seconds LEASE-SECONDS)))))))))

;; is this job held by this executor, on THIS attempt, and still running?
;;   -> 'ok | 'canceled | 'not-holder | 'not-running | 'not-found
;;
;; 'canceled is how a REMOTE worker learns it was stopped (SCHED-8). There is no
;; handler to return here, so the heartbeat is the only channel back: a worker
;; whose heartbeat says `canceled` stops and drops its result. The holder and the
;; token are checked FIRST, so the verdict only ever goes to the worker actually
;; running the job.
;;
;; The token is what makes "this attempt" answerable (issue #24). Without it, an
;; executor whose lease lapsed mid-run — and which then re-claimed the same job —
;; could complete it with the older run's result, because executor_id and status
;; both matched. A caller that sends no token is refused whenever the row carries
;; one, which every claim since 0031 does.
(define (holder-check conn ex job-id [token #f])
  (define r (query-maybe-row conn "SELECT executor_id, status, claim_token FROM jobs WHERE id = ?" job-id))
  (define st (and r (vector-ref r 1)))
  (define stopping? (and (member st '("canceling" "canceled")) #t))
  (cond [(not r) 'not-found]
        ;; queued / done / error answer 'not-running exactly as they always have;
        ;; only the two cancellation states are held back for the holder check,
        ;; so a stranger can never learn that somebody's job was canceled.
        [(and (not stopping?) (not (equal? st "running"))) 'not-running]
        [(not (equal? (vector-ref r 0) (hash-ref ex 'id))) 'not-holder]
        [(let ([ct (vector-ref r 2)])
           (and (not (sql-null? ct)) (not (equal? ct token)))) 'not-holder]
        [stopping? 'canceled]
        [else 'ok]))

(define (worker-heartbeat! conn ex job-id #:token [token #f] #:state [state #f])
  (define v (holder-check conn ex job-id token))
  (cond
    [(eq? v 'ok)
     (define lease (+ (now) LEASE-SECONDS))
     (query-exec conn "UPDATE jobs SET lease_until = ? WHERE id = ?" lease job-id)
     (touch-executor! conn ex state)
     lease]
    [else v]))

;; a result is accepted only from the current holder; it is validated by the
;; kind's #:validate (a bad shape is the WORKER's mistake and fails the job)

;; ---- what a worker's call cost, recorded where the job is settled ----------
;;
;; The route that enqueued a pull job already logs a row, but it is written from
;; the waiting side: its `ms` spans the queue wait as well as the call and it
;; cannot know the tokens the model produced. This row is the other half — the
;; job's own start and finish and the worker's reported token count. Both rows
;; carry `job_id`, so the pair is one call and answers "how long did the model
;; run" and "what did the team wait".
;;
;; A failure here NEVER fails the settle: losing a log line is an operational
;; problem, losing a worker's completed job is somebody's answer (RED-17).
(define (record-worker-call! conn ex job-id result status #:error-kind [error-kind #f])
  (with-handlers ([exn:fail?
                   (lambda (e)
                     (eprintf "model request not recorded for job ~a: ~a\n" job-id (exn-message e)))])
    (define r (query-row conn "SELECT team_id, user_id, kind, payload, started_epoch FROM jobs WHERE id = ?" job-id))
    (define payload
      (with-handlers ([exn:fail? (lambda (_) (hasheq))])
        (string->jsexpr (unseal-payload job-id (vector-ref r 3)))))
    (define started (let ([v (vector-ref r 4)]) (and (number? v) v)))
    (define model (let ([m (hash-ref payload 'model #f)]) (and (string? m) m)))
    (model-request-record! conn
      #:team (vector-ref r 0)
      #:user (vector-ref r 1)
      #:executor (hash-ref ex 'name #f)
      #:transport "pull"
      #:operation (if (regexp-match "embed" (format "~a" (vector-ref r 2))) "embed" "chat")
      #:model model
      #:messages (hash-ref payload 'messages '())
      #:tokens (and (hash? result) (hash-ref result 'tokens_used #f))
      #:status status
      #:error-kind error-kind
      #:job-id job-id
      #:ms (and started (* 1000 (max 0 (- (current-seconds) started)))))))

;; A job that ends without this instance seeing a model call: released, lapsed or canceled.
;; The row is written rather than left out, so a reader can tell "no call happened" from
;; "nobody recorded it". Failure to record never fails the settle (RED-17).
(define (record-unserved! conn ex job-id kind)
  (record-worker-call! conn (or ex (hasheq 'name #f)) job-id #f "unserved" #:error-kind kind))

;; SETTLING IS FENCED, NOT ONLY CHECKED. `holder-check` reads the row and the
;; write that follows it is a second statement, so an operator's cancel landing
;; between them (running -> canceling) would be OVERWRITTEN by done/error — the
;; decision somebody made, undone by a race measured in microseconds. SCHED-8's
;; fence is the status plus the claim token, which is exactly the guard `finish!`
;; and `settle-canceling!` already use on the scheduler side; here it answers with
;; a count, and a count of zero means the same thing any other non-holder does.
(define (fence-for token)
  ;; → (values sql-tail params). A worker written before #24 sends no token, and
  ;; `holder-check` admits it only when the row carries none, so the fence has to
  ;; say the same thing rather than refusing a caller the check just allowed.
  (if (string? token)
      (values " AND status = 'running' AND claim_token = ?" (list token))
      (values " AND status = 'running' AND claim_token IS NULL" '())))

;; → #t when the guarded write is the one that LANDED.
;;
;; THIS IS A RETURNING GUARD, NOT A READ-BACK, and the difference is a bill.
;; `query-exec` answers nothing on this wrapper (Racket's db library returns
;; void), so the fence used to be checked by READING THE ROW BACK: "it now
;; carries our status with no claim token". That cannot tell the winner from a
;; loser, because the row it reads is the WINNER's write. Two `complete` posts
;; carrying the same claim token — a retried request, a worker that re-sends
;; after a timeout — both passed `holder-check` while the row was still
;; `running`, both issued the guarded UPDATE, and both then read back `done` and
;; answered ok: the job was billed twice and `record-worker-call!` wrote two
;; model-request rows for one call. A `RETURNING id` answers the only question
;; that matters — did MY statement change the row — which is #17's rule for the
;; claim, arriving at the settle.
(define (fenced-write? conn sql params)
  (define r (apply query conn sql params))
  (and (rows-result? r) (pair? (rows-result-rows r))))

(define (worker-complete! conn ex job-id result #:token [token #f])
  (define v (holder-check conn ex job-id token))
  (cond
    ;; the worker has stopped — that is what this call proves — so the slot is
    ;; genuinely free now and the row can settle. The result is discarded: it
    ;; answers a question the caller withdrew.
    [(eq? v 'canceled) (when (settle-canceling! conn job-id token) (record-unserved! conn ex job-id "canceled")) 'canceled]
    [(not (eq? v 'ok)) v]
    [else
     (define kind (query-value conn "SELECT kind FROM jobs WHERE id = ?" job-id))
     (define problem ((remote-kind-validator kind) result))
     (cond
       [problem
        (define-values (fence fparams) (fence-for token))
        (define landed?
          (fenced-write? conn
            (string-append "UPDATE jobs SET status = 'error', error = ?, claim_token = NULL, "
                           (finished-set) " WHERE id = ?" fence " RETURNING id")
            (append (list (seal-error job-id (string-append "worker returned a bad result: " problem))
                          job-id)
                    fparams)))
        (cond
          [(not landed?) 'not-running]
          [else
           ;; the call happened and produced nothing usable, so it is logged as an
           ;; error rather than left out: an invisible failed call is the one an
           ;; operator cannot explain later
           (record-worker-call! conn ex job-id result "error" #:error-kind "transport")
           'ok])]
       [else
        (define-values (fence fparams) (fence-for token))
        (define landed?
          (fenced-write? conn
            (string-append "UPDATE jobs SET status = 'done', result = ?, claim_token = NULL, "
                           (finished-set) " WHERE id = ?" fence " RETURNING id")
            (append (list (seal-result job-id (jsexpr->string result)) job-id) fparams)))
        (cond
          [(not landed?) 'not-running]
          [else
           (define team (query-value conn "SELECT team_id FROM jobs WHERE id = ?" job-id))
           ((scheduler-record!) conn team result)
           (record-worker-call! conn ex job-id result "ok")
           'ok])])]))

(define (worker-fail! conn ex job-id message #:token [token #f])
  (define v (holder-check conn ex job-id token))
  (cond
    [(eq? v 'canceled) (when (settle-canceling! conn job-id token) (record-unserved! conn ex job-id "canceled")) 'canceled]
    [(not (eq? v 'ok)) v]
    [else
     (define-values (fence fparams) (fence-for token))
     (define landed?
       (fenced-write? conn
         (string-append "UPDATE jobs SET status = 'error', error = ?, claim_token = NULL, "
                        (finished-set) " WHERE id = ?" fence " RETURNING id")
         (append (list
                  ;; the worker's own message, which may quote what it was handed
                  (seal-error job-id (format "executor ~a: ~a" (hash-ref ex 'name) message))
                  job-id)
                 fparams)))
     (cond
       [(not landed?) 'not-running]
       [else
        (record-worker-call! conn ex job-id #f "error" #:error-kind "transport")
        'ok])]))

;; Hand a job back without spending an attempt (issue #61).
;;
;; Fenced exactly like `worker-complete!` and `worker-fail!`: `holder-check`
;; first, so only the holder of THIS attempt can release it and a stranger can
;; never learn anything about somebody's job. A release while the job is being
;; CANCELED settles it, as a fail does — the cancellation wins, and re-queueing
;; work somebody stopped is the one outcome nobody asked for.
;;
;; `attempt` is deliberately NOT incremented. That is the whole issue: a worker
;; that finds it lacks the model has told us something about ITSELF, and spending
;; one of the job's three lives for it retired jobs that nothing was wrong with.
;;
;; -> 'ok | 'failed (the ceiling) | whatever holder-check answered
;; A release writes an `unserved` model-request row: the worker never asked a model, and the
;; row says so with error_kind "released" rather than leaving a reader to infer it.
(define (worker-release! conn ex job-id #:token [token #f] #:reason [reason #f])
  (define v (holder-check conn ex job-id token))
  (cond
    [(eq? v 'canceled) (when (settle-canceling! conn job-id token) (record-unserved! conn ex job-id "canceled")) 'canceled]
    [(not (eq? v 'ok)) v]
    [else
     (define why (if (member reason RELEASE-REASONS) reason "other"))
     (define n (add1 (let ([r (query-maybe-value conn "SELECT releases FROM jobs WHERE id = ?" job-id)])
                       (if (or (not r) (sql-null? r)) 0 r))))
     (define team (let ([t (query-maybe-value conn "SELECT team_id FROM jobs WHERE id = ?" job-id)])
                    (if (or (not t) (sql-null? t)) sql-null t)))
     ;; Audited BEFORE the write, for FLEET-1's reason: the re-queue clears
     ;; `executor_id`, and afterwards nothing says which host let go of the work.
     ;; A box that releases everything is exactly what an operator needs to find.
     (audit! conn #:action "job.released" #:actor-type "executor" #:actor-id (hash-ref ex 'id)
             #:team-id team #:resource-type "job" #:resource-id job-id
             #:result (if (> n MAX-RELEASES) "exhausted" "requeued")
             #:meta (jsexpr->string (hasheq 'executor (hash-ref ex 'name) 'reason why
                                            'releases n 'max_releases MAX-RELEASES)))
     (cond
       [(> n MAX-RELEASES)
        (define-values (fence fparams) (fence-for token))
        (define landed?
          (fenced-write? conn
            (string-append "UPDATE jobs SET status = 'error', error = ?, executor_id = NULL, "
                           "lease_until = NULL, claim_token = NULL, releases = ?, "
                           (finished-set) " WHERE id = ?" fence " RETURNING id")
            (append (list (seal-error job-id
                           (format "no executor would run it: released ~a times (last by ~a: ~a)"
                                   MAX-RELEASES (hash-ref ex 'name) why))
                          n job-id)
                    fparams)))
        (cond
          [(not landed?) 'not-running]
          [else (record-unserved! conn ex job-id "released") 'failed])]
       [else
        (define-values (fence fparams) (fence-for token))
        (define landed?
          (fenced-write? conn
            (string-append "UPDATE jobs SET status = 'queued', executor_id = NULL, lease_until = NULL, "
                           "claim_token = NULL, started_at = NULL, started_epoch = NULL, "
                           "releases = ?, released_by = ?, release_after = ? WHERE id = ?" fence
                           " RETURNING id")
            (append (list n (hash-ref ex 'id) (+ (now) RELEASE-BACKOFF) job-id) fparams)))
        (cond
          [(not landed?) 'not-running]
          [else (record-unserved! conn ex job-id "released") 'ok])])]))

;; ---- PULL-9: a worker reads the documents ITS OWN job names ------------------
;;
;; A pull executor runs the work but could read nothing: `infer.chat` carries
;; messages, so an OCR or CV job on a GPU box had no way to get at the bytes. The
;; fence is three conditions, and it adds NO authorization code — the same move
;; repo-put! made with its hook:
;;
;;   1. the caller is the current holder of THIS attempt (`holder-check`, so the
;;      claim_token must match — a lapsed attempt reads nothing);
;;   2. the object is REFERENCED BY THAT JOB'S PAYLOAD. A worker token is not a
;;      key to the team's repository; it opens the documents the job it is
;;      running is about, and nothing else. The payload's shape is the kind's
;;      business, so the check is over every string value in it rather than a
;;      fixed field name;
;;   3. the read happens as the JOB'S OWN USER, so `can?` decides exactly as it
;;      would for that person on the request path — visibility, grants, the org
;;      gate and token scopes included.
;;
;; `as` is "bytes" (base64, capped at TELEMACHUS_MAX_UPLOAD like every other
;; inline read) or "text" (the extractor's answer, with a scan reported as a
;; REASON beside a null text rather than as an error — the branch an OCR worker
;; exists to take).

;; every string anywhere in a jsexpr, so a kind may name its documents under any
;; key or nest them in a list without this needing to know the shape
(define (jsexpr-strings x)
  (cond [(string? x) (list x)]
        [(list? x) (append-map jsexpr-strings x)]
        [(hash? x) (append-map jsexpr-strings (hash-values x))]
        [else '()]))

(define (worker-document conn ex job-id object-id #:token [token #f]
                         #:version [version #f] #:as [as "bytes"])
  (define v (holder-check conn ex job-id token))
  (cond
    [(not (eq? v 'ok)) v]
    [(string=? object-id "") 'no-object]
    [else
     (define r (query-row conn "SELECT team_id, user_id, payload FROM jobs WHERE id = ?" job-id))
     ;; Unsealed before the warrant check. The handler swallows, so a missed
     ;; unseal here would answer 'not-in-job — safe, and wrong: the worker would
     ;; be refused a document its own job names.
     (define payload (with-handlers ([exn:fail? (lambda (_) (hasheq))])
                       (string->jsexpr (unseal-payload job-id (vector-ref r 2)))))
     (cond
       [(not (member object-id (jsexpr-strings payload))) 'not-in-job]
       [else
        (define p (user-principal conn (vector-ref r 1) (vector-ref r 0)))
        ;; `can?` refuses by RAISING (repo-get), while a missing row answers #f.
        ;; Both collapse to the same verdict here on purpose: "does not exist or
        ;; is not yours to read" is one answer, as it is in the knowledge graph.
        ;; issue #84: the read is the JOB'S USER's — that is who `can?` answered
        ;; for — but the ACTOR is the executor, because an auditor asked "who
        ;; viewed this" needs to see that a machine did, and which one. The two
        ;; are different questions and the entry answers both.
        (define-values (o in)
          (with-read-context
            (read-context "worker" #f #f job-id #f "executor" (hash-ref ex 'id))
            (lambda ()
              (with-handlers ([exn:fail? (lambda (_) (values #f #f))])
                (repo-open conn p object-id #:version version)))))
        (cond
          [(not in) 'no-such-document]
          [(equal? as "text")
           (define-values (text reason)
             (dynamic-wind void
                           (lambda () (extract-text in (hash-ref o 'content_type)))
                           (lambda () (close-input-port in))))
           (hasheq 'id (hash-ref o 'id) 'key (hash-ref o 'key)
                   'content_type (hash-ref o 'content_type)
                   'text (or text 'null)
                   'reason (if reason (symbol->string reason) 'null))]
          [else
           (define bs (dynamic-wind void (lambda () (port->bytes in)) (lambda () (close-input-port in))))
           (if (> (bytes-length bs) (max-upload-bytes))
               'too-large
               (hasheq 'id (hash-ref o 'id) 'key (hash-ref o 'key)
                       'content_type (hash-ref o 'content_type)
                       'filename (hash-ref o 'filename "")
                       'version_id (hash-ref o 'version_id)
                       'size (bytes-length bs)
                       'bytes_b64 (bytes->string/utf-8 (base64-encode bs #""))))])])]))

;; issue #62: the WRITE counterpart of PULL-9. A worker puts a document DERIVED
;; from one its own job names — the text layer an OCR box produced, the verdict a
;; judge host decided — and the asymmetry LAY-6 closed for out-of-process plugins
;; closes here for remote workers. Same three conditions as the read, and the
;; same "no new authorization code":
;;
;;   1. the caller holds THIS attempt (lease + claim_token);
;;   2. `source` appears in the job's own payload. The derivation is the whole
;;      warrant for the write — a worker token is not a key to the team's
;;      repository, and an output anchored to nothing would be exactly that.
;;      There is deliberately no standalone put;
;;   3. the write happens as the JOB'S OWN USER, so `can?` (files:write), the
;;      storage quotas and the org gate all decide as they would for that person.
;;
;; The output follows derive!'s rule to the letter: repo-put! takes the SOURCE's
;; visibility, and only then does repo-inherit! copy the grants and write the
;; derivation row — never reorder those — and #:derived? is set so an opted-in
;; trigger cannot fire on a worker's own output, the loop that bit the pipeline
;; once already. Bytes ride base64 over the existing wire, capped at
;; TELEMACHUS_MAX_UPLOAD: a worker is not a way past the front door's ceiling.
(define (worker-derive! conn ex job-id #:token [token #f]
                        #:source [source-id ""] #:key [key ""] #:bytes-b64 [b64s ""]
                        #:content-type [ct ""] #:filename [fn ""])
  (define v (holder-check conn ex job-id token))
  (cond
    [(not (eq? v 'ok)) v]
    [(string=? source-id "") 'no-source]
    [(string=? key "") 'no-key]
    [(string=? b64s "") 'no-bytes]
    [else
     (define bs (with-handlers ([exn:fail? (lambda (_) #f)])
                  (base64-decode (string->bytes/utf-8 b64s))))
     (cond
       [(or (not bs) (zero? (bytes-length bs))) 'bad-bytes]
       [(> (bytes-length bs) (max-upload-bytes)) 'too-large]
       [else
        (define r (query-row conn "SELECT team_id, user_id, payload FROM jobs WHERE id = ?" job-id))
        ;; see the note on the read above: a missed unseal refuses rather than raises
        (define payload (with-handlers ([exn:fail? (lambda (_) (hasheq))])
                          (string->jsexpr (unseal-payload job-id (vector-ref r 2)))))
        (cond
          [(not (member source-id (jsexpr-strings payload))) 'not-in-job]
          [else
           (define p (user-principal conn (vector-ref r 1) (vector-ref r 0)))
           ;; as in the read: a forbidden source and a missing one collapse to ONE
           ;; answer, so a payload id can never be used as an existence oracle
           (define src (with-handlers ([exn:fail? (lambda (_) #f)])
                         (repo-get conn p source-id)))
           ;; SEC-9 — THE DERIVATION WARRANTS THE READ AND MUST ALSO BOUND THE
           ;; WRITE, AND UNTIL NOW IT BOUNDED NOTHING. PULL-9's rule is that "a
           ;; worker token is not a key to the team's repository" and PULL-13's
           ;; is that "the derivation IS the warrant for the write" — but the
           ;; warrant was only ever checked against the SOURCE, while `key` was
           ;; whatever the worker said. So a worker holding a claim on ANY job of
           ;; a team could name the key of ANY document that job's user may
           ;; write — a form template, a contract, a published document — and
           ;; replace its current version with bytes of its choosing, from a
           ;; source with nothing to do with it. The derivation row then said the
           ;; new version came from that unrelated source, and "Processed by"
           ;; rendered it.
           ;;
           ;; The bound is narrow on purpose: an EXISTING object at that key must
           ;; already derive from THIS source. So the re-run case — a worker
           ;; writing its own earlier output again, which is the only overwrite
           ;; anybody has asked for — still works, and a worker may still create
           ;; a NEW object wherever it likes, which costs storage it is charged
           ;; for, is visible, is deletable and is audited. The wider bound
           ;; (`key` must sit under the SOURCE's key, which is what every
           ;; in-tree deriver does) was considered and declined: it would refuse
           ;; a third-party worker's own naming scheme to prevent untidiness
           ;; rather than harm, and the harm here is clobbering something that
           ;; was already there.
           ;;
           ;; An object the job's user cannot READ collapses into the same answer
           ;; rather than raising, so the key cannot be used as an existence
           ;; oracle either — the rule the source lookup two lines up already
           ;; follows.
           (define clash
             (and src
                  (with-handlers ([exn:fail? (lambda (_) 'unreadable)])
                    (repo-get conn p key #:by-key (vector-ref r 0)))))
           (define clash-ok?
             (cond
               [(not clash) #t]                       ; nothing there: a create
               [(eq? clash 'unreadable) #f]
               [else (let ([ds (with-handlers ([exn:fail? (lambda (_) '())])
                                 (or (repo-derivations conn p (hash-ref clash 'id)) '()))])
                       (for/or ([d (in-list ds)])
                         (equal? (hash-ref d 'source_object_id) source-id)))]))
           (cond
             [(not src) 'no-such-document]
             [(not clash-ok?) 'key-not-derived]
             [else
              ;; a refusal from the write itself — files:write, an invalid key, a
              ;; storage quota — is the JOB USER's refusal and comes back verbatim:
              ;; the worker needs to know why, and the target is its own new object,
              ;; not somebody's secret
              (with-handlers ([exn:fail? (lambda (e) (cons 'refused (exn-message e)))])
                (define o (repo-put! conn p #:key key #:port (open-input-bytes bs)
                                     #:content-type (if (string=? ct "") "application/octet-stream" ct)
                                     #:filename (if (string=? fn "") key fn)
                                     #:visibility (hash-ref src 'visibility)
                                     #:max-bytes (max-upload-bytes)
                                     #:derived? #t))
                (repo-inherit! conn p #:source (hash-ref src 'id) #:target (hash-ref o 'id))
                (audit! conn #:action "job.document.derived" #:actor-type "executor"
                        #:actor-id (hash-ref ex 'id) #:team-id (vector-ref r 0)
                        #:resource-type "repo_object" #:resource-id (hash-ref o 'id)
                        #:meta (jsexpr->string (hasheq 'job_id job-id
                                                       'executor (hash-ref ex 'name "")
                                                       'source source-id
                                                       'key (hash-ref o 'key))))
                (hasheq 'ok #t
                        'object_id (hash-ref o 'id) 'version_id (hash-ref o 'version_id)
                        'key (hash-ref o 'key) 'version (hash-ref o 'version)
                        'derived_from (hash-ref src 'id)))])])])]))

;; an expired lease returns the job to the queue with attempt+1; past MAX-ATTEMPTS
;; it fails with the reason. Called from the scheduler's idle tick and by tests.
;;
;; FLEET-1: every expiry is AUDITED, and the entry is written BEFORE the UPDATE.
;; The requeue sets `executor_id` to NULL — it has to, the job is nobody's again —
;; so after the UPDATE the only record of which machine dropped the work is gone.
;; Without the entry a job one flaky box failed three times is indistinguishable
;; from three boxes that each tried once, which is the question an operator asks
;; first. Writing it here rather than deriving it later is the whole point: there
;; is nothing left to derive it from.
;;
;; No dedup, unlike QUOTA-3's `quota.exhausted`: that one is re-decided for every
;; queued job on every tick, while an expiry happens once per attempt and is
;; bounded by MAX-ATTEMPTS.
(define (reap-leases! conn)
  ;; every claim carries a lease now — a pull worker's and the pool's alike — so
  ;; this recovers an in-process job whose worker died as well as a remote one.
  ;; (`lease_until < ?` already skips a NULL lease; those are swept at boot by
  ;; the scheduler's reap-orphans!.)
  (define expired (query-rows conn
    (string-append "SELECT id, attempt, team_id, executor_id, kind FROM jobs "
                   "WHERE status = 'running' AND lease_until < ?") (now)))
  ;; A CANCELING job whose lease lapsed is settled, never re-queued: the holder is
  ;; gone (or ignored its cancellation past SCHED-9's ceiling), and re-running work
  ;; somebody stopped is the one outcome nobody asked for. This is also what frees
  ;; the slot of a handler that hung — see with-lease in the scheduler.
  (define stopping (query-list conn
    "SELECT id FROM jobs WHERE status = 'canceling' AND lease_until IS NOT NULL AND lease_until < ?" (now)))
  (for ([id (in-list stopping)])
    (when (settle-canceling! conn id) (record-unserved! conn #f id "canceled")))
  (for ([r (in-list expired)])
    (define id (vector-ref r 0)) (define attempt (vector-ref r 1))
    ;; straight through, not through `nz`: that answers the SYMBOL 'null for a
    ;; JSON reader, and audit! wants sql-null for an absent column.
    (define team (let ([v (vector-ref r 2)]) (if (sql-null? v) sql-null v)))
    (define ex-id (let ([v (vector-ref r 3)]) (and (not (sql-null? v)) v)))
    (define ex-name (executor-name conn ex-id))
    ;; the ORIGINAL condition, inverted and named — `(< attempt MAX-ATTEMPTS)`
    ;; requeues, so the job fails on the attempt that is no longer below the cap.
    ;; `(>= (add1 attempt) …)` reads more naturally and costs the job an attempt.
    (define last? (>= attempt MAX-ATTEMPTS))
    ;; `team-id` is the JOB's team, because audit-list filters by it: an entry
    ;; without one is invisible to exactly the people whose work stopped — the
    ;; gap QUOTA-3 had to close for a deferred job, and the one `user.2fa.reset`
    ;; still has.
    (audit! conn #:action "job.lease.expired" #:actor-type "system"
            #:team-id team #:resource-type "job" #:resource-id id
            #:result (if last? "exhausted" "requeued")
            #:meta (jsexpr->string (hasheq 'kind (vector-ref r 4)
                                           'attempt attempt
                                           'max_attempts MAX-ATTEMPTS
                                           'executor_id (or ex-id 'null)
                                           'executor (or ex-name 'null)
                                           'lease_seconds LEASE-SECONDS)))
    (record-unserved! conn (hasheq 'name ex-name) id "expired")
    (if (not last?)
        (query-exec conn (string-append "UPDATE jobs SET status = 'queued', executor_id = NULL, lease_until = NULL, "
                                        "claim_token = NULL, attempt = ? WHERE id = ?")
                    (add1 attempt) id)
        (begin
          (audit! conn #:action "job.attempts.exhausted" #:actor-type "system"
                  #:team-id team #:resource-type "job" #:resource-id id
                  #:result "error"
                  #:meta (jsexpr->string (hasheq 'kind (vector-ref r 4)
                                                 'attempts MAX-ATTEMPTS
                                                 'holders (map (lambda (h) (or h 'null)) (lease-holders conn id)))))
          (query-exec conn
            (string-append "UPDATE jobs SET status = 'error', error = ?, executor_id = NULL, lease_until = NULL, "
                           "claim_token = NULL, " (finished-set) " WHERE id = ?")
            (seal-error id (exhausted-message conn id)) id))))
  (+ (length expired) (length stopping)))

;; The name of an executor, or #f for an in-process job (executor_id is NULL) or
;; a row that has since been deleted. A name, not an id, because the id is what
;; the audit meta carries and the name is what an operator recognises.
(define (executor-name conn id)
  (and id (let ([v (query-maybe-value conn "SELECT name FROM executors WHERE id = ?" id)])
            (and v (not (sql-null? v)) v))))

;; Which machines held this job, oldest attempt first, read back out of the trail
;; the expiries above wrote. `#f` for an attempt the pool held in process.
(define (lease-holders conn id)
  (for/list ([m (in-list (query-list conn
                           (string-append "SELECT meta FROM audit_log WHERE action = 'job.lease.expired' "
                                          "AND resource_id = ? ORDER BY at_us ASC") id))])
    (and (not (sql-null? m))
         (with-handlers ([exn:fail? (lambda (_) #f)])
           (let ([h (string->jsexpr m)])
             (and (hash? h) (let ([n (hash-ref h 'executor 'null)]) (and (string? n) n))))))))

;; The stored error names the machines that dropped it. "no executor completed it
;; in 3 attempts" was true and told an operator nothing: the first thing they want
;; to know is whether it was one bad box three times or three boxes once each, and
;; that is the difference between retiring a host and looking at the job.
(define (exhausted-message conn id)
  (define held (lease-holders conn id))
  (define named (filter string? held))
  (cond
    [(null? named)
     (format "no worker completed it in ~a attempts (leases expired; in process)" MAX-ATTEMPTS)]
    [(= 1 (length (remove-duplicates named)))
     (format "no executor completed it in ~a attempts (leases expired on ~a~a)"
             MAX-ATTEMPTS (car named)
             (if (= (length named) (length held)) "" ", and in process"))]
    [else
     (format "no executor completed it in ~a attempts (leases expired on ~a)"
             MAX-ATTEMPTS (string-join (map (lambda (h) (or h "in process")) held) ", "))]))

;; ---- routing a synchronous model call to a pull executor (PULL-5) --------------------
;; Enqueue an infer.chat sub-job and wait for a worker to complete it. Bounded:
;; a caller inside a job is itself under a lease; a request-path caller gets the
;; same bound. The sub-job carries parent_job_id so claim exempts it from the
;; team cap (its parent holds the slot) and requirements naming the executor.
(define WAIT-SECONDS 300)
(define (pull-dispatch! conn #:team team #:user user #:executor name #:messages msgs
                        #:model [model #f] #:temperature [temp 0.7] #:parent [parent #f]
                        #:response-format [rf #f] #:finish-reason [finish-reason #f])
  (define fleet? (fleet-request? name))
  (define ex (and (not fleet?) (executor-by-name conn name)))
  (when (and (not fleet?) (not ex)) (error 'run-chat "no executor named ~a" name))
  ;; #173: WHAT GOES IN `requirements` IS THE WHOLE OF THE CHANGE.
  ;;
  ;; A pinned call writes `executor`, and `executor-can-run?` then admits that
  ;; host and no other — which is correct for "run this there" and is exactly
  ;; what made a fleet unreachable: if the named box is busy, paused, drained or
  ;; dead, the job waits for IT while idle siblings poll an empty queue.
  ;;
  ;; A fleet call writes no `executor` at all, so every live host that matches
  ;; is a candidate and the claim decides. That is the same shape as a job
  ;; enqueued by hand with no requirements, which is the only thing that has
  ;; ever fanned out here.
  ;;
  ;; The MODEL is carried when one was named and omitted when none was. Both
  ;; halves matter on a mixed fleet: carried, capability matching still bites
  ;; and a 4 GB card is never offered a 7B job; omitted, a worker answers with
  ;; the first model it declared, which is what "any host, any model it has"
  ;; honestly means. A worker that declares NO models cannot take a job that
  ;; names one (the rule #197 corrected), so naming a model is also how an
  ;; undeclared host is kept out.
  (define want-model (and (string? model) model))
  (define job-model (or want-model (and ex (hash-ref ex 'model)) 'null))
  ;; Nothing to wait FOR is a refusal, not a 300-second wait (see fleet-can-run?).
  (when (and fleet?
             (not (fleet-can-run? conn #:kind "infer.chat" #:team team
                                  #:requirements (if want-model (hasheq 'model want-model) (hasheq)))))
    (error 'run-chat
           (if want-model
               (format "no live worker declares ~a — start one, or name a model the fleet has" want-model)
               "no live worker can run this — the fleet is empty, drained or retired")))
  ;; response_format rides in the payload (issue #18): a worker must be able to
  ;; answer a schema request, or a pull executor could not run the same call the
  ;; local path can.
  (define id (enqueue-job! conn #:team team #:user user #:kind "infer.chat"
                           #:payload (let ([pl (hasheq 'messages msgs 'model job-model 'temperature temp)])
                                       (if rf (hash-set pl 'response_format rf) pl))
                           #:requirements (cond
                                            [(and fleet? want-model) (hasheq 'model want-model)]
                                            [fleet? (hasheq)]
                                            [else (hasheq 'executor name 'model job-model)])
                           #:parent parent))
  (let loop ([waited 0])
    (define r (query-row conn "SELECT status, result, error FROM jobs WHERE id = ?" id))
    (define st (vector-ref r 0))
    (cond
      [(equal? st "done")
       (define res (string->jsexpr (unseal-result id (vector-ref r 1))))
       ;; a worker may answer with `reply` or with content parts (issue #18); the
       ;; validator has already refused parts that carry no text
       (define reply
         (cond [(string? (hash-ref res 'reply #f)) (hash-ref res 'reply)]
               [else (let-values ([(t _p) (content->text (hash-ref res 'content ""))]) t)]))
       ;; A third value, the job's id, so the route's own request-log row can
       ;; name the call the worker will report on. Without it the pair of rows a
       ;; pull call writes could not be joined, and a count of rows would count
       ;; one model call twice.
       ;; the provider's own reason for stopping, when the worker carried one, into the caller's box:
       ;; `run-chat` fills it for a caller that asked, and a reply cut at the model's ceiling is
       ;; otherwise indistinguishable from a complete one. Three values stay, because every caller
       ;; destructures three.
       (when finish-reason (set-box! finish-reason (hash-ref res 'finish_reason #f)))
       (values reply (let ([t (hash-ref res 'tokens_used #f)]) (if (number? t) t 0)) id)]
      [(member st '("error" "canceled"))
       (error 'run-chat "executor ~a: ~a" (if fleet? "the fleet" name)
              (let ([e (vector-ref r 2)]) (if (sql-null? e) st (unseal-error id e))))]
      [(> waited WAIT-SECONDS)
       (query-exec conn (string-append "UPDATE jobs SET status = 'canceled', " (finished-set)
                                        " WHERE id = ? AND status IN ('queued','running')") id)
       (error 'run-chat "executor ~a: no worker completed the request within ~a s"
              (if fleet? "the fleet" name) WAIT-SECONDS)]
      [else (sleep 0.25) (loop (+ waited 0.25))])))
