#lang racket/base

;; server/routes.rkt — the HTTP surface, declared (slice 60, DOCGEN-2).
;;
;; Every route is one entry: method, path pattern, the handler's KEY, the
;; permission it enforces (if any), how it authenticates, the feature flag it
;; sits behind, and one line of documentation. `route` in server/main.rkt
;; dispatches over this list, and `telemachus-docs` renders docs/reference/api.md
;; from it — so the table is the documentation, and public-ness is DECLARED rather
;; than a comment beside a cond clause. main.rkt refuses to boot if an entry names
;; a handler it does not have, or has a handler no entry names.
;;
;; This module is pure data on purpose: no database, no server, so the docs CLI
;; can require it without booting anything.
;;
;; Path patterns: literal segments, `:name` for one segment, `*name` for the rest
;; of the path (joined with "/", and "" when there is none). First match wins, in
;; list order — keep a
;; specific pattern (/api/workflows/schema) above the parameterized one it would
;; otherwise fall into (/api/workflows/:slug).
;;
;; `auth`: 'public (no credential), 'bearer (a session or API token — `with-auth`
;; or `current-principal`), 'provision (the hosted-mode provisioning token),
;; 'superadmin / 'org-admin (the two multi-tenancy planes, which the dispatcher
;; puts behind `with-mt` FIRST so the flag gate's 404 beats a 403), and 'handler
;; for the one route that accepts a bearer OR something else and must decide for
;; itself.
;;
;; SINCE #110 r2 THE DISPATCHER ENFORCES THIS FIELD, and `perm` too when the
;; permission is role-scoped — see `dispatch` in main.rkt for why a
;; resource-scoped permission is deliberately left to the handler. The permission is the
;; one the handler ENFORCES with require-perm on its main path; owner-ok and
;; resource grants may admit a caller the role would not (see the RBAC design).

(require racket/string racket/list "shapes.rkt")

(provide (struct-out rt) R ROUTES match-route match-routes route-params
         plugin-route-path)

;; Plugin-contributed routes (slice 63) live under ONE platform-fixed prefix that
;; carries the plugin id — /api/x/<plugin-id>/… — so a plugin cannot shadow a core
;; route or another plugin's, by construction rather than by a check.
(define PLUGIN-ROUTE-PREFIX "/api/x/")
(define (plugin-route-path plugin-id path)
  (string-append PLUGIN-ROUTE-PREFIX plugin-id "/" (regexp-replace #rx"^/+" path "")))

;; `scope` is #110 r2's: 'role means the dispatcher may check `perm` by ROLE
;; before the handler runs; 'resource means `can?` must weigh it against a
;; particular note, document or workflow definition, where owner-ok and a GRANT
;; also admit — so a role pre-check would be STRICTER than the handler's own and
;; would refuse exactly what sharing exists for (DSH-1).
;;
;; It is per ROUTE and not per permission, which is the correction this slice
;; cost: `files:read` on /api/repo-obj/:id/content has a resource to weigh, and
;; on /api/retention there is none — same permission, different answer. Deriving
;; it from the permission left /api/retention unprotected by the dispatcher while
;; looking covered, and the control that strips a handler's own check is what
;; showed it.
(struct rt (method path handler auth perm feature doc scope body query raw returns) #:transparent)

;; One `?name=` a route reads: (list name type text). Described, not enforced: a value
;; a handler cannot use has always fallen back to its default, and refusing one now
;; would break callers that work. test/api-shapes-tests.rkt holds this list to what the
;; handlers read, both ways.
(define (opt name type text) (list name type text))

;; The JSON a route answers when it succeeds: (list status schema), from the notation in
;; shapes.rkt or the name of a shape. NOT CHECKED IN PRODUCTION — an answer is already
;; made, and refusing to send it helps nobody — and always checked under the test
;; suites (TMACH_CHECK_RESPONSES), which is what stops it going out of date.
(define (answers status spec)
  (list status (if (regexp-match? #px"^[A-Z]\\w*$" spec) (hasheq '$ref (string-append "#/components/schemas/" spec)) (shape spec))))

(define (R method path handler
           #:auth [auth 'bearer] #:perm [perm #f] #:feature [feature #f] #:doc doc
           ;; 'role by default: the common case is a permission the role decides,
           ;; and defaulting the OTHER way would silently stop the dispatcher
           ;; checking a route somebody forgot to annotate.
           #:scope [scope 'role]
           ;; #227 slice 2b: the request body's SHAPE, as a JSON Schema in the
           ;; subset domain/tools/jsonschema.rkt validates. #f — the default, and
           ;; still most routes — means UNDECLARED, and an undeclared route
           ;; behaves exactly as it did before shapes existed. See `body-object`.
           #:body [body #f]
           #:query [query '()]          ; (listof (opt …))
           ;; the media type of a body that is NOT JSON: a file's own bytes
           #:raw [raw #f]
           #:returns [returns #f])      ; (answers …), or #f for not described
  (rt method path handler auth perm feature doc scope body query raw returns))

;; ---- request shapes (#227 slice 2b) -------------------------------------------------
;;
;; WHERE A SHAPE LIVES WAS THE OWNER'S DECISION (8 Nov 2026): on the route's own
;; entry, beside its permission and its prose. The table is already the one thing
;; the dispatcher enforces and both reference pages are generated from, so a shape
;; here is enforced and published by the machinery that exists — a form beside
;; the handler would have to be joined back by handler key, and a handler with no
;; form would be invisible rather than an absence anybody could see.
;;
;; A DECLARED SHAPE IS ENFORCED, OR IT ROTS. `dispatch` validates the body against
;; it after authentication, the feature flag and a role permission, and before the
;; handler runs, so a route that declares a shape cannot be called with a body
;; that contradicts it. That is #113's and #110 r2's rule: a declaration nothing
;; checks is documentation that a generated reference then publishes as fact.
;;
;; THE SCHEMA STATES THE SHAPE AND THE DOMAIN KEEPS THE VALUES. A field's TYPE and
;; whether it is required belong here; which visibilities or note formats exist
;; does not, because those are closed vocabularies with a home in the domain
;; (`NOTE-FORMATS`, the visibility check) and an `enum` here would be a second
;; copy that drifts — `executor-can-run?`'s shape. The domain's refusal still
;; names the bad value; the shape refuses the wrong KIND of value, which is the
;; case that used to reach a `hash-ref` or a SQL bind and come back a 500.
;;
;; OPEN UNLESS SAID OTHERWISE, and that is the one place this differs from the
;; validator's own default. jsonschema.rkt treats an object with no
;; `additionalProperties` as CLOSED, which is right for a model's extraction and
;; wrong for retrofitting a shape onto a route callers already use: every route
;; here ignored a field it did not read, so closing one is a behaviour change for
;; whoever sends extra fields today. `#:closed? #t` is that decision, per route.
(define (body-object fields #:required [required '()] #:closed? [closed? #f])
  (hasheq 'type "object" 'properties fields 'required required
          'additionalProperties (not closed?)))
;; one field of one or more JSON types
(define (of . types) (hasheq 'type (if (null? (cdr types)) (car types) types)))
(define (array-of item) (hasheq 'type "array" 'items item))

(define ROUTES
  (list
   ;; ---- the console and static assets ------------------------------------------------
   (R "GET" "/"            'ui #:auth 'public #:doc "The console (or the beta funnel when TMACH_HOME=beta). The HTML title is rewritten from instance branding.")
   (R "GET" "/index.html"  'ui #:auth 'public #:doc "The console.")
   (R "GET" "/login"       'ui #:auth 'public #:doc "The console, sign-in first — a URL that never depends on the beta landing.")
   (R "GET" "/activate"    'ui #:auth 'public #:doc "The console, on the magic-link activation screen (hosted mode).")
   (R "GET" "/health"      'health #:auth 'public #:doc "Liveness: {ok, multitenant} and nothing else — version, KDF and TLS state are on GET /api/admin/status.")
   (R "GET" "/beta-sdk.js" 'beta-sdk #:auth 'public #:doc "The browser SDK a Tier-B onboarding bundle loads (window.Telemachus.beta).")
   (R "GET" "/api/openapi.json" 'openapi
      #:query (list (opt "tag" "string" "One area, such as `notes`"))
      #:doc "This server's own API as OpenAPI 3.1, its plugins' routes included. `?tag=` answers one area, which is what an agent with a small context should ask for.")
   (R "GET" "/llms.txt" 'llms #:doc "A short guide to this API for an AI agent: how to sign in, what a refusal means, the common tasks and the list of areas.")
   (R "GET" "/docs/*path" 'docs-page #:auth 'public #:doc "The API reference page and its files. The page itself holds nothing: it asks for the description with the reader's own session.")
   (R "GET" "/console/*path" 'console-file #:auth 'public #:doc "One of the console's own script files (static/console/*.js), served same-origin so the console's `script-src 'self'` policy admits it with no inline block and no nonce.")
   (R "GET" "/beta/bundle/:plugin/*path" 'bundle-file #:auth 'public #:doc "A file from a Tier-B onboarding plugin's PUBLIC landing bundle (plugins/<id>/landing/) — the funnel a prospect sees before signing in.")
   ;; issue #20: the authenticated counterpart. `bundle/` is reserved by the
   ;; platform under every plugin's prefix, and core routes match before plugin
   ;; ones, so a plugin cannot serve its own screens from a public cached path.
   (R "POST" "/api/x/:plugin/bundle-ticket" 'plugin-bundle-ticket #:doc "Mint a short-lived ticket for this plugin's authenticated bundle, so its pages can be OPENED in a browser (issue #43); the first response sets it as a cookie scoped to that bundle path.")
   ;; #:auth 'handler — a BEARER or a bundle TICKET, and only the handler can tell
   ;; which (issue #43). The dispatcher must not pre-authenticate it: doing so
   ;; refuses the ticket navigation before the handler ever looks, which is what
   ;; #110 r2 did on its first run and `server-smoke.sh` caught in four
   ;; assertions. Named rather than left as 'bearer, so the exception is a
   ;; declaration instead of a surprise.
   (R "GET" "/api/x/:plugin/bundle/*path" 'plugin-bundle #:auth 'handler #:doc "A file from a loaded plugin's AUTHENTICATED bundle (plugins/<id>/bundle/): a bearer token is required — or a ticket from bundle-ticket, in ?ticket= or the cookie it sets — and the response is never cached by a shared cache.")
   (R "GET" "/beta/template" 'beta-template #:auth 'public
      #:query (list (opt "lang" "string" "A language code such as `ja`"))
      #:doc "The Tier-C sandboxed HTML template, localized by the experience overlay.")

   ;; ---- instance: config, branding, localization ------------------------------------
   (R "GET" "/api/config"   'config #:auth 'public #:doc "Public instance configuration: home mode, multi-tenancy flag, the localization policy (default locale, available locales, whether switching is enabled). The sign-in screen reads it before anyone has a token.")
   (R "GET" "/api/branding" 'branding-get #:auth 'public #:doc "Title, tagline, logo and theme tokens. Public: the sign-in screen renders them. On a company's hostname, or for its signed-in user, the company's own (TEN-2d).")
   (R "PUT" "/api/branding" 'branding-put #:perm "instance:manage" #:doc "Set the instance title, tagline and theme. A theme token that is unknown, malformed, or below the WCAG contrast floor is a 400 naming it.")
   ;; Retention rules (#86 r3). Three scopes, because the layers tighten: the
   ;; instance sets a ceiling, an org shortens it for its own data, a team
   ;; shortens further for its own.
   (R "GET" "/api/retention" 'retention-get #:perm "files:read" #:doc "The caller's EFFECTIVE retention policy, with `sources` naming which layer set each value — instance, org or team. The layers TIGHTEN: a shorter horizon wins and `null` (keep for ever) loses to any number, so a team cannot keep data longer than its org allows. Nothing is deleted unless a rule is configured; an unconfigured instance has no rules and sweeps nothing.")
   (R "PUT" "/api/retention" 'retention-put #:perm "settings:manage" #:doc "Set the TEAM's retention rules: `max_age_days`, `delete_derived_after_days`, `purge_job_payloads_after_days`. Each is a whole number of days or null. **0 is refused** — it would delete a document on arrival — and a field nobody defined is refused rather than dropped, because a rule that does nothing while you believe data is being deleted is the worst way to be wrong. A team may only SHORTEN what its org and the instance allow.")
   (R "GET" "/api/retention/plan" 'retention-plan-get #:perm "files:read" #:doc "What the policy WOULD delete right now, and nothing else: the object trees, the derived objects, the job payloads, and how many objects a legal hold is protecting. A retention rule runs unattended, which makes it the one most in need of a dry run. An object under legal hold is absent from the plan rather than filtered later, so the plan never promises something a rule cannot touch.")
   (R "POST" "/api/repo-obj/:id/legal-hold" 'legal-hold-put #:perm "files:manage" #:scope 'resource #:doc "Place or release a legal hold on an object: `{\"hold\": true|false}`. While held, deletion BY RULE is refused — a retention sweep skips it and says how many it skipped. This is the flag r4 will build a prefix-level surface on; it ships with the rules because a schedule that deletes is a one-way door and a hold is the only thing that can stop one.")
   (R "GET" "/api/executor-policy" 'executor-policy-get #:perm "instance:manage" #:doc "The instance's executor policy (#91 req 4): per sensitivity LABEL, which executors may be sent the text of a document carrying it. `attribute` names the LAY-4 object attribute the label is read from, and `unknown_executors` lists any name in the policy that no executor answers to — a typo there fails closed, so it is reported rather than refused.")
   (R "PUT" "/api/executor-policy" 'executor-policy-put #:perm "instance:manage" #:doc "Set the instance's executor policy: `{\"labels\": {\"<label>\": {\"executors\": [...], \"default_model\": false, \"allow_redacted\": true}}}`. The list governs UNREDACTED text; redacted text may travel unless `allow_redacted` is false. An unknown field is refused rather than dropped. With NO policy document at either tier nothing is governed, whatever a document is labelled.")
      (R "DELETE" "/api/executor-policy" 'executor-policy-clear #:perm "instance:manage" #:doc "Drop the instance's executor policy, which is the only way to turn the feature OFF: `{\"labels\": {}}` is still a configured policy, and a configured policy refuses every label it does not mention. An org policy, if one exists, then governs on its own.")
   (R "GET" "/api/session-policy" 'session-policy-get #:perm "instance:manage" #:doc "The instance session timeouts (issue #38): idle_seconds, absolute_seconds, warn_seconds, with the shipped defaults and the accepted bounds.")
   (R "PUT" "/api/session-policy" 'session-policy-put #:perm "instance:manage" #:doc "Set the instance session timeouts. null on a field means no limit on that axis; an org may tighten these and may never loosen them.")
   (R "POST" "/api/branding/logo" 'branding-logo #:perm "instance:manage" #:doc "Upload the instance logo (replaces the mark and the wordmark).")
   (R "GET" "/api/i18n/catalog" 'i18n-catalog #:auth 'public
      #:query (list (opt "locale" "string" "A language code such as `ja`"))
      #:doc "The console's strings for ?locale=, resolved through the fallback chain server-side. Public: the sign-in screen needs them.")
   (R "PUT" "/api/i18n" 'i18n-put #:perm "instance:manage" #:doc "Set the instance default locale and whether users may switch.")
   (R "GET" "/api/l10n/coverage" 'l10n-coverage #:perm "localization:read"
      #:query (list (opt "locale" "string" "A language code such as `ja`"))
      #:doc "Per-locale coverage of the Localization Manager's catalog: total, approved, machine, missing, stale.")
   (R "GET" "/api/l10n/messages" 'l10n-messages #:perm "localization:read"
      #:query (list (opt "locale" "string" "A language code; `ja` unless given")
                    (opt "status" "string" "Only strings in this state")
                    (opt "namespace" "string" "Only this group of strings")
                    (opt "q" "string" "Part of a string or its key")
                    (opt "limit" "integer" "How many to answer, 50 unless given and at most 200")
                    (opt "offset" "integer" "How many to skip"))
      #:doc "The messages of one locale, filterable by ?status=, ?ns=, ?q=, paged.")
   (R "POST" "/api/l10n/import" 'l10n-import #:perm "localization:manage" #:doc "Pull the catalogs on disk into the Manager's tables.")
   (R "POST" "/api/l10n/export" 'l10n-export #:perm "localization:manage" #:doc "Write a locale's APPROVED strings back to locales/<locale>.json. Refuses a locale with nothing approved.")
   (R "POST" "/api/l10n/draft" 'l10n-draft #:perm "localization:manage" #:doc "Queue AI drafts for a locale's missing strings, in batches of 20 scheduler jobs, quota-metered.")
   (R "POST" "/api/l10n/discard" 'l10n-discard #:perm "localization:manage" #:doc "Remove a locale's machine drafts (never a human's work).")
   (R "PUT" "/api/l10n/messages/:id" 'l10n-submit #:perm "localization:translate" #:doc "Submit a translation for one message.")
   (R "POST" "/api/l10n/review/:id" 'l10n-review #:perm "localization:review" #:doc "Approve or send back a translation. A translator cannot approve their own.")

   ;; ---- beta onboarding ----------------------------------------------------------------
   (R "GET" "/api/beta/config" 'beta-config #:auth 'public
      #:query (list (opt "lang" "string" "A language code such as `ja`"))
      #:doc "The published onboarding experience's public slice (fields, copy, theme) in one language.")
   (R "OPTIONS" "/api/beta/signup" 'cors-preflight #:auth 'public #:doc "CORS preflight for a sandboxed Tier-C template.")
   (R "OPTIONS" "/api/beta/config" 'cors-preflight #:auth 'public #:doc "CORS preflight for a sandboxed Tier-C template.")
   (R "OPTIONS" "/api/beta/challenge" 'cors-preflight #:auth 'public #:doc "CORS preflight for a sandboxed Tier-C template.")
   (R "GET" "/api/beta/experience" 'beta-experience-get #:doc "The team's draft onboarding experience, including the judge prompt.")
   (R "PUT" "/api/beta/experience" 'beta-experience-put #:doc "Save a draft of the onboarding experience.")
   (R "POST" "/api/beta/experience/publish" 'beta-experience-publish #:doc "Publish the saved draft; it then wins over the ENV-seeded default.")
   (R "POST" "/api/beta/assets" 'beta-asset-upload #:doc "Upload an onboarding asset (logo, hero image, font), base64 in JSON, capped at 2 MiB.")
   (R "GET" "/api/beta/assets" 'beta-assets #:doc "List the team's onboarding assets.")
   (R "GET" "/api/beta/asset/:id" 'beta-asset #:auth 'public #:doc "Serve one onboarding asset. Public: the funnel and the branding logo load it without a token.")
   (R "DELETE" "/api/beta/asset/:id" 'beta-asset-delete #:doc "Delete an onboarding asset.")
   (R "GET" "/api/beta/challenge" 'beta-challenge #:auth 'public #:doc "A proof-of-work challenge the funnel solves before signing up.")
   (R "POST" "/api/beta/signup" 'beta-signup #:auth 'public #:doc "Submit the onboarding form: validated against the published experience, anti-abuse gated, judged by the model when configured.")
   (R "GET" "/api/beta/prospects" 'beta-prospects #:doc "List the prospects the funnel captured, with signals and verdicts.")
   (R "POST" "/api/beta/prospects/:id/decide" 'beta-decide #:doc "Accept or decline a prospect.")

   ;; ---- accounts, sessions, hosted provisioning ---------------------------------------
   (R "POST" "/api/bootstrap" 'bootstrap #:auth 'public #:doc "First run only: create the operator, the first org and team. Returns the operator's token. Refuses once the instance has a user.")
   (R "POST" "/api/provision" 'provision #:auth 'provision #:doc "Hosted mode: provision this instance with exactly one owner and a magic activation link.")
   (R "POST" "/api/activate" 'activate #:auth 'public #:doc "Hosted mode: redeem an activation token and set the owner's password.")
   (R "POST" "/api/instance/suspend" 'tenant-suspend #:auth 'provision #:doc "Hosted mode: suspend the tenant (writes are refused with 402).")
   (R "POST" "/api/instance/resume" 'tenant-resume #:auth 'provision #:doc "Hosted mode: resume a suspended tenant.")
   (R "POST" "/api/instance/quota" 'instance-quota #:auth 'provision #:doc "Hosted mode: set a quota limit for the tenant's team.")
   (R "POST" "/api/password-reset" 'password-reset-request #:auth 'public #:doc "Ask for a password reset link: {address}. PUBLIC, and it answers the SAME thing whether or not that address has an account — a reset endpoint that distinguished them would enumerate accounts for anybody who can type, which is the question #117 closed a timing oracle on at the sign-in screen. The link is mailed to a VERIFIED address only, and only for an active account, so nothing is sent to an address that has never answered. Throttled per address AND per source with a 429, because this is an endpoint that makes the instance send mail to somebody a stranger named. With no transport configured nothing is queued and the answer is still the same. The reset is transactional: it ignores the notification categories, or turning the last one off would be a way to lock yourself out permanently.")
   (R "POST" "/api/password-reset/confirm" 'password-reset-confirm #:auth 'public #:doc "Set a new password from a reset link: {token, password}. PUBLIC and carrying no bearer, which it cannot avoid — the person asking is by definition one who cannot sign in. The token is single-use, expires in an hour and is refused if it was minted for anything else. Every session is revoked and the login throttle is cleared; `users.status` is deliberately NOT touched, so a suspended account stays suspended. A session is returned ONLY when the account has no second factor — with TOTP enrolled `signed_in` is false and the person signs in with their code, because this path does not go through the check that enforces it. Every way it can fail answers one refusal.")
   (R "POST" "/api/login" 'login #:auth 'public #:body (body-object (hasheq 'username (of "string") 'password (of "string") 'code (of "string")) #:required '("username" "password"))
      #:returns (answers 200 "token user_id team_id")
      #:doc "Sign in with username and password (and a TOTP code when 2FA is enabled). Returns a bearer token. Attempts are throttled per address and per account with a growing delay (429 and `Retry-After`), every attempt is audited as `user.login`, and an account may be locked outright when the operator sets TMACH_LOGIN_LOCK_FAILURES (423, cleared by an operator password reset).")
   ;; issue #118: a person's OWN sessions. No permission — these are the caller's
   ;; own rows, scoped by user_id and kind in the statement itself. Deliberately
   ;; not GET /api/tokens, which is the TEAM's API tokens behind settings:manage
   ;; and would have handed a member the team's machine credentials to read.
   (R "GET" "/api/sessions" 'sessions-list
      #:returns (answers 200 "sessions:[object] max:integer|null")
      #:doc "The caller's own browser sessions — prefix, when each was created and last used, when it expires, and which one this request is holding. Never a token.")
   (R "POST" "/api/logout" 'logout #:doc "End the session this request is holding. The console's sign-out called nothing before this, so the bearer stayed valid until it expired.")
   (R "DELETE" "/api/sessions" 'sessions-revoke-others #:doc "End every OTHER session of the caller — \"sign out everywhere else\". Not everywhere: a password change already ends them all, this one keeps the session you are using.")
   (R "DELETE" "/api/sessions/:id" 'session-revoke #:doc "End one of the caller's own sessions. A session that is not theirs and one that does not exist are the same 404.")
   (R "POST" "/api/2fa/enable" '2fa-enable #:doc "Enable TOTP two-factor authentication for the caller; returns the secret and a set of single-use recovery codes, once.")
   (R "POST" "/api/2fa/recovery-codes" '2fa-codes-new #:doc "Issue a fresh set of single-use recovery codes, invalidating any outstanding ones; returned once (issue #26).")
   (R "GET" "/api/2fa/recovery-codes" '2fa-codes-get #:doc "How many of the caller's recovery codes are still unspent. Never the codes themselves.")
   (R "DELETE" "/api/2fa" '2fa-reset #:doc "Turn the caller's own TOTP off, so the old seed and its recovery codes stop working and they must enrol again.")
   (R "DELETE" "/api/admin/users/:id/2fa" 'admin-2fa-reset #:perm "instance:manage" #:doc "Revoke a user's TOTP seed (issue #19): a seed that may sit in a database dump cannot be rotated by using it, so an operator can force a re-enrolment.")
   (R "POST" "/api/password" 'password #:doc "Change the caller's password. Every session the old password could have minted is revoked, including this one, so the caller signs in again; machine tokens (api, worker) are left alone.")
   (R "GET" "/api/whoami" 'whoami
      #:returns (answers 200 "user_id team_id org_id:string|null permissions:[string] is_operator:boolean locale timezone:object multitenant:boolean session_policy:object help:object build:object")
      #:doc "The caller: user, team, operator flag, org, org role, locale, permissions.")
   (R "POST" "/api/profile" 'profile
      #:body (shape "locale?:string|null timezone?:string|null" 'timezone "An IANA name such as `Asia/Tokyo`")
      #:returns (answers 200 "ok:boolean locale:string|null timezone:object")
      #:doc "Update the caller's own durable preferences: `locale` and `timezone` (an IANA zone name, e.g. \"Europe/London\"). Either may be sent alone. An unknown timezone is refused rather than silently substituted — somebody quietly given UTC for a typo finds out from a report that arrives at the wrong hour. The reply carries the effective timezone and which layer answered it.")
   (R "POST" "/api/members" 'add-member #:perm "members:manage"
      #:body (shape "username? email? role? password?" 'email "Sends an invitation instead of making the account at once" 'role "member unless given")
      #:returns (answers 201 "user_id role username? token? invited?:boolean status? queued?:boolean")
      #:doc "Add somebody to the caller's team with a role, in one of two forms. With `username` it is unchanged: the account is created ACTIVE and the reply carries a `*:*` session token for it, which is right for a script and means the caller holds a credential for somebody else's account. With `email` it is an INVITATION: the account is created `invited` so it cannot sign in, the address is held pending rather than written to `users.email` (nothing is verified until it answers), a link is mailed, and the reply carries NO token — the invitee chooses their own password, and redeeming the link is what both activates the account and proves the address, so no second confirmation message is sent. `username` may be given alongside `email` when the username should not be the address; it defaults to the address. On an instance with no transport nothing is sent and the link comes back once so it can be handed over, which is the only honest answer — an invitation nobody can act on is worse than one delivered by hand.")
   (R "POST" "/api/members/:id/invite" 'member-resend-invite #:perm "members:manage" #:doc "Send an invitation again. Only for a member who has not accepted yet: on an ACTIVE account this would mint a link that sets a password, which is a password reset — and that has its own route, its own throttle, its own shorter horizon and an answer that does not say whether the address has an account. Re-posting the invitation itself is a 409 because the username exists by then, so without this an expired invitation leaves somebody unreachable except through an operator. Re-claiming the address renews its expiry, and the older link stops working.")
   (R "GET" "/api/members" 'members-list
      #:returns (answers 200 "members:[Member]")
      #:doc "The team's members and roles.")
   ;; #137: the zones this instance has data for, derived from the tz database on
   ;; disk — a client cannot offer a picker without it.
   (R "GET" "/api/timezones" 'timezones #:doc "Every IANA timezone this instance has data for, derived from the tz database on disk rather than a list in the source, so a tzdata upgrade needs no release.")
   (R "PATCH" "/api/members/:id" 'member-role #:perm "members:manage"
      #:body (shape "role")
      #:returns (answers 200 "ok:boolean user_id role")
      #:doc "Change a member's team role: {role}. The last owner cannot be demoted — a team with no owner cannot grant anyone the permission to fix it.")
   (R "DELETE" "/api/members/:id" 'member-remove #:perm "members:manage"
      #:returns (answers 200 "ok:boolean user_id tokens_revoked:integer")
      #:doc "Remove a member from the team: the membership is deactivated and every token they hold FOR THIS TEAM is revoked. The last owner cannot be removed.")
   (R "GET" "/api/admin/status" 'admin-status #:perm "instance:read" #:doc "Instance status: version and build, KDF, TLS, multi-tenancy and secrets-at-rest state, the database dialect, the schema's applied/pending migrations, the active blob store, the drain window, and counts of users, teams, orgs.")

   ;; ---- multi-tenancy: superadmin plane, then org-admin plane ----------------------
   (R "POST" "/api/orgs" 'orgs-create #:auth 'superadmin #:perm "instance:manage" #:doc "Create a company: org, first team, owner. An explicit slug is a natural key (409 on re-run).")
   (R "GET" "/api/orgs" 'orgs-list #:auth 'superadmin #:perm "instance:manage" #:doc "List every org on the instance.")
   (R "POST" "/api/orgs/:ref/suspend" 'org-suspend #:auth 'superadmin #:perm "instance:manage" #:doc "Suspend a company (id or slug); every team in it becomes read-only.")
   (R "POST" "/api/orgs/:ref/resume" 'org-resume #:auth 'superadmin #:perm "instance:manage" #:doc "Resume a suspended company.")
   (R "POST" "/api/orgs/:ref/quota" 'org-quota #:auth 'superadmin #:perm "instance:manage" #:doc "Set an org-level quota; teams nest beneath it.")
   (R "GET" "/api/orgs/:ref" 'org-get #:auth 'superadmin #:perm "instance:manage" #:doc "One company, its teams and quotas.")
   (R "PATCH" "/api/orgs/:ref" 'org-update #:auth 'superadmin #:perm "instance:manage" #:doc "Rename a company, change its plan (re-applies the plan's caps), and/or set its hostname ({domain}, null to clear): the console on that host wears the company's branding before sign-in (TEN-2d).")
   (R "POST" "/api/admin/users/:id/tokens" 'admin-user-token #:perm "instance:manage" #:doc "Issue a machine token for a service account: {name?, scopes?, ttl?}, where ttl is seconds or \"never\". A monitoring probe, a harvest or a backup never signs in, and `POST /api/tokens` mints for the CALLER, so without this the only way such an account could hold a long-lived token was to hold `settings:manage` itself. The audit names the operator who issued it and the account it speaks for. An operator account is refused: an operator signs in and uses `POST /api/tokens`.")
   (R "POST" "/api/admin/users/:id/password" 'admin-password-reset #:perm "instance:manage" #:doc "Set a user's password when they are locked out: {new_password}. Their sessions are revoked. The way back in for someone who cannot sign in and cannot receive mail — no verified address, or an instance with no transport configured. Where mail works, POST /api/password-reset is the self-service path and needs no operator.")
   (R "POST" "/api/admin/seed-tenants" 'seed-tenants #:auth 'superadmin #:perm "instance:manage" #:doc "Seed Acme and Globex with known dev passwords — demo fixture only.")
   (R "GET" "/api/org" 'my-org #:auth 'org-admin #:perm "org:read" #:doc "The caller's own company.")
   (R "GET" "/api/org/teams" 'my-org-teams #:auth 'org-admin #:perm "org:read" #:doc "The teams in the caller's company.")
   (R "POST" "/api/org/teams" 'my-org-team-create #:auth 'org-admin #:perm "org:manage" #:doc "Create a team in the caller's company.")
   (R "POST" "/api/org/teams/:ref/quota" 'my-org-team-quota #:auth 'org-admin #:perm "org:manage" #:doc "Set ONE team's quota limit from the company plane (issue #113): {dimension, limit, window?} for a team of the caller's own company, named by id or slug. The team-tier POST /api/quota only ever sets the caller's OWN team, so without this an org admin administering several teams had to hold a token in each. A team outside the company answers 404 — it does not exist for this caller.")
   (R "GET" "/api/org/members" 'my-org-members #:auth 'org-admin #:perm "org:manage" #:doc "The people in the caller's company, for the org administrator who manages them: one row each with their org role, their team roles, and whether an address is proven or still pending. The address itself is never in this reply, and neither flag is a recovery path: a person with no proven address cannot receive a recovery link, and this is how an administrator sees that.")
   (R "POST" "/api/org/members" 'my-org-member-add #:auth 'org-admin #:perm "org:manage" #:doc "Add a person to a team in the caller's company, optionally with an org role (org_admin, org_owner, org_reader). Two forms, as on the team plane: with `username` the account is created and the reply carries a `*:*` session for it, as this route always has; with `email` it is an INVITATION and the reply carries no session, the account is created `invited`, the address is held pending until it answers, a link is mailed, and redeeming it both activates the account and proves the address. An invited org_admin is an org_admin when they accept. On an instance with no transport the link comes back once so it can be handed over.")
   (R "POST" "/api/org/members/:id/invite" 'my-org-member-resend #:auth 'org-admin #:perm "org:manage" #:doc "Send a company invitation again, for a member who has not accepted yet. The company plane's mirror of the team route, and it exists because an org administrator is usually not a member of the team the person was invited to. A member of another company answers 404.")
   (R "PATCH" "/api/org/members/:id" 'my-org-member-role #:auth 'org-admin #:perm "org:manage" #:doc "Set or clear a person's org role — the way an existing user becomes an org_reader (TEN-2h). Never your own.")
   ;; ---- the company's external parties (MAIL-EXT) ---------------------------
   ;; A contact is somebody outside the company: a broker, a supplier, a customer.
   ;; Reading them is `org:read`; changing them is `org:manage`; SENDING to one is
   ;; `org:mail`, its own permission because it spends the company's standing with
   ;; the relays.
   (R "GET" "/api/org/contacts" 'my-org-contacts #:auth 'org-admin #:perm "org:read"
      #:query (list (opt "status" "string" "active or suppressed; all unless given"))
      #:doc "The company's external parties, newest first, with their suppression state. `?status=active` or `?status=suppressed` narrows it. The address is in this reply because this is the company's own record of who it corresponds with, and the route is the company plane.")
   (R "POST" "/api/org/contacts" 'my-org-contact-add #:auth 'org-admin #:perm "org:manage" #:doc "Add an external party: {address, name?, org_name?, locale?}. The address is unique within the company, compared case-insensitively, and a duplicate is refused rather than merged — adding a supplier twice is a mistake, and merging it silently would hide that somebody typed a different name for the same address.")
   (R "GET" "/api/org/contacts/:id" 'my-org-contact #:auth 'org-admin #:perm "org:read" #:doc "One external party. Another company's id answers 404, because the scope is in the statement.")
   (R "PATCH" "/api/org/contacts/:id" 'my-org-contact-update #:auth 'org-admin #:perm "org:manage" #:doc "Suppress or unsuppress: {status, reason?}. A suppression refuses every send to that address before a quota is spent, and it is reversible because a single failure report is evidence of an attempt rather than proof of non-delivery (RFC 3464).")
   (R "DELETE" "/api/org/contacts/:id" 'my-org-contact-delete #:auth 'org-admin #:perm "org:manage" #:doc "Erase an external party: the contact, its action tokens, its delivery rows and the replies it sent, in one transaction. The audit log keeps the fact that sends happened and never the address, because that log is chained, exported and kept through an erasure.")
   (R "GET" "/api/org/inbound" 'my-org-inbound #:auth 'org-admin #:perm "org:read" #:doc "The replies that arrived in the company's inbound mailbox, newest first: who they came from, the subject, the body, when, and whether the message is `stored` or `quarantined` — a reply that arrived after its token expired, which may be shown and may not be acted on. The platform stores them and does not try to understand the prose; showing them is the product's job, because the inbox is a plugin and core may not require one.")
   (R "POST" "/api/org/mail" 'my-org-mail #:auth 'org-admin #:perm "org:mail" #:doc "Send a message to an external party: {contact, template, data, link}. The words come from a closed template registry and `data` carries ids, never prose — an email API a caller can hand arbitrary text and an arbitrary recipient is a spam cannon with the instance's own From identity behind it. A suppressed contact, a missing transport and a duplicate answer `{queued: 0, reason}` rather than an error, because all three are ordinary states.")
   (R "GET" "/api/org/audit" 'my-org-audit #:auth 'org-admin #:perm "org:read"
      #:query (list (opt "limit" "integer" "How many to answer, 50 unless given"))
      #:doc "The company's audit trail.")
   (R "GET" "/api/org/retention" 'my-org-retention-get #:auth 'org-admin #:perm "org:read" #:doc "The company's own retention rules (#86 r3). An org may SHORTEN what the instance allows for its own data and may never extend it.")
   (R "PUT" "/api/org/retention" 'my-org-retention-put #:auth 'org-admin #:perm "org:manage" #:doc "Set the company's retention rules. Same vocabulary and same refusals as the team route; the effective value for a team is the shortest of instance, org and team.")
   (R "GET" "/api/timezone" 'timezone-get #:perm "instance:read" #:doc "The instance default timezone, the fallback used when nothing is set (UTC), and how many zones this instance has data for.")
   (R "PUT" "/api/timezone" 'timezone-put #:perm "instance:manage" #:doc "Set the instance default timezone: {timezone}. It is a FALLBACK and not a floor — a company or a person may each choose their own, because a timezone is not a control and nobody is protected by being forced into the wrong clock.")
   (R "GET" "/api/org/timezone" 'my-org-timezone-get #:auth 'org-admin #:perm "org:read" #:doc "The company's own default timezone, the instance's, and what a member of this company gets when they have set none themselves.")
   (R "PUT" "/api/org/timezone" 'my-org-timezone-put #:auth 'org-admin #:perm "org:manage" #:doc "Set the company's default timezone: {timezone}. A user's own choice still wins over it.")
   (R "DELETE" "/api/org/timezone" 'my-org-timezone-clear #:auth 'org-admin #:perm "org:manage" #:doc "Drop the company's default timezone; its users fall back to the instance default.")
   (R "GET" "/api/org/executor-policy" 'my-org-executor-policy-get #:auth 'org-admin #:perm "org:read" #:doc "The company's own executor policy, the instance's, the EFFECTIVE one and `sources` naming which tiers mentioned each label. Where both tiers name a label the permitted executors are the INTERSECTION and both flags are ANDed, so a company narrows what the instance allows and can never widen it; a label only one tier names is that tier's to decide.")
   (R "PUT" "/api/org/executor-policy" 'my-org-executor-policy-put #:auth 'org-admin #:perm "org:manage" #:doc "Set the company's executor policy. Same vocabulary and same refusals as the instance route; the answer carries the effective policy as well as what was stored, because a company that named an executor the instance does not allow for that label gets the intersection.")
   (R "DELETE" "/api/org/executor-policy" 'my-org-executor-policy-clear #:auth 'org-admin #:perm "org:manage" #:doc "Drop the company's executor policy; its documents fall back to the instance's. A label NEITHER tier names is refused outright, so clearing a policy that was the only one naming a label stops that label's text going anywhere.")
      (R "GET" "/api/org/session-policy" 'my-org-session-policy-get #:auth 'org-admin #:perm "org:read" #:doc "The company's own session timeouts, the instance's, and the effective policy after the instance floor is applied.")
   (R "PUT" "/api/org/session-policy" 'my-org-session-policy-put #:auth 'org-admin #:perm "org:manage" #:doc "Set the company's session timeouts. Only tightening takes effect: a value looser than the instance's is answered with the instance's.")
   (R "DELETE" "/api/org/session-policy" 'my-org-session-policy-clear #:auth 'org-admin #:perm "org:manage" #:doc "Drop the company's session timeouts; its users fall back to the instance policy.")
   (R "GET" "/api/org/branding" 'my-org-branding-get #:auth 'org-admin #:perm "org:read" #:doc "The company's own branding (TEN-2d) — or the instance's, with own:false, when it has set none.")
   (R "PUT" "/api/org/branding" 'my-org-branding-put #:auth 'org-admin #:perm "org:manage" #:doc "Set the company's title, tagline, logo and theme: what the console wears on the company's hostname and for its signed-in users. Theme tokens are validated and contrast-gated exactly as the instance's are.")
   (R "DELETE" "/api/org/branding" 'my-org-branding-clear #:auth 'org-admin #:perm "org:manage" #:doc "Drop the company's branding; its users see the instance's again.")
   (R "POST" "/api/org/branding/logo" 'my-org-branding-logo #:auth 'org-admin #:perm "org:manage" #:doc "Upload the company's logo (base64) and make it the company's mark.")

   ;; ---- notes and text documents ----------------------------------------------------
   (R "POST" "/api/notes" 'notes-create #:perm "notes:write" #:body (body-object (hasheq 'title (of "string") 'body (of "string") 'visibility (of "string") 'format (of "string") 'template (of "boolean") 'tags (array-of (of "string"))))
      #:returns (answers 201 "Note")
      #:doc "Create a note with a visibility. `template: true` marks the note as a template, which the console offers as a starting point for a new note; it is otherwise an ordinary note.")
   (R "GET" "/api/notes" 'notes-list #:perm "notes:read"
      #:query (list (opt "limit" "integer" "How many to answer, 50 unless given and at most 200")
                    (opt "offset" "integer" "How many to skip")
                    (opt "tag" "string" "Only notes with this tag. Repeat it to ask for several at once")
                    (opt "template" "integer" "1 for templates only, 0 to leave them out")
                    (opt "scope" "string" "`org` reads every team in your company that you may read; otherwise your own team"))
      #:returns (answers 200 "notes:[Note] total:integer limit:integer offset:integer")
      #:doc "List a page of the notes the caller can read, newest first, with `total`, `limit` and `offset`; `?limit=` defaults to 50 and is capped at 200, `?offset=` walks. `?tag=` is repeatable and several are an AND. `?scope=org` spans every team in the company (an org_reader sees team-visible notes, never private ones). `total` counts the window and not what the caller may read, so a page may come back short. `?template=1` lists templates only and `?template=0` leaves them out; every note carries `template`.")
   (R "POST" "/api/documents" 'documents-create #:perm "files:write"
      #:body (shape "title content? key?:string|null visibility?" 'content "Markdown" 'key "A folder ending in `/`, or a full key. One is made from the title if you leave it out" 'visibility "private, team or shared")
      #:returns (answers 201 "Document")
      #:doc "Create a text document (a repository object with content_type text/markdown). `key` files it into a project (#239): a key ending in `/` is a folder and the filename is composed from the title, a full key is taken verbatim, and an absent or blank one composes `documents/<slug>-<id8>.md` as before.")
   (R "GET" "/api/documents" 'documents-list #:perm "files:read"
      #:query (list (opt "offset" "integer" "How many to skip")
                    (opt "prefix" "string" "Only documents whose key starts with this, such as `reports/`"))
      #:returns (answers 200 "documents:[object] folders:Folders next_offset:integer|null")
      #:doc "List text documents — every non-derived `text/markdown` object in the team, narrowed to one project by `?prefix=`. `folders` carries the paths directly under that prefix, derived from the keys that exist and filtered to what the caller may read.")
   (R "GET" "/api/documents/:id" 'documents-get #:perm "files:read" #:scope 'resource
      #:returns (answers 200 "Document")
      #:doc "One text document with its body.")
   (R "PUT" "/api/documents/:id" 'documents-update #:perm "files:write" #:scope 'resource
      #:body (shape "title?:string|null content?:string|null visibility?:string|null" 'visibility "private, team or shared")
      #:returns (answers 200 "Document")
      #:doc "Update a text document's title, body or visibility (a new version).")
   (R "DELETE" "/api/documents/:id" 'documents-delete #:perm "files:delete" #:scope 'resource
      #:returns (answers 200 "ok:boolean id")
      #:doc "Delete a text document.")
   (R "GET" "/api/note-tags" 'note-tags #:perm "notes:read"
      #:query (list (opt "scope" "string" "`org` reads every team in your company that you may read; otherwise your own team"))
      #:returns (answers 200 "tags:[object]")
      #:doc "Every tag in use in the team, with how many notes the caller can read carry it. The list is DERIVED from the tags on those notes (#245) — nothing stores which tags exist, so a tag cannot be empty and stops existing when its last note drops it. ?scope=org spans the company.")
   ;; ORG-11 — ABOVE the `:id` patterns, like `/api/notes/:id/links`: first match
   ;; wins in list order.
   (R "POST" "/api/notes/import" 'notes-import #:perm "notes:write"
      #:query (list (opt "visibility" "string" "private, team or shared"))
      #:raw "text/plain"
      #:returns (answers 201 "Note")
      #:doc "Import an org file as a note (#246). The request BODY is the org text itself, not JSON, so `curl --data-binary @note.org` is the whole of it; `?visibility=` sets the note's visibility. `#+TITLE:` becomes the title and `#+FILETAGS:` the tags, through the same normalization a typed tag gets; everything else is the body, verbatim. A file with no `#+TITLE:` imports untitled — it is then reachable by id and not by name, because a link resolves a title. Capped well under the control plane's own body limit; a larger document belongs in the repository.")
   ;; #247 — ABOVE the `:id` patterns for `/api/notes/import`'s own reason: first
   ;; match wins in list order, so `/api/notes/graph` written below would be read
   ;; as a note whose id is the word "graph".
   (R "GET" "/api/notes/graph" 'notes-graph #:perm "notes:read"
      #:query (list (opt "note" "string" "Start from this note's id. Without it, the whole team's notes")
                    (opt "depth" "integer" "How many links to follow, 1 unless given"))
      #:returns (answers 200 "nodes:[object] edges:[object] focus:string|null total:integer truncated:boolean reason:string|null ambiguous:integer")
      #:doc "The team's note graph, as nodes and edges (#247). `?note=<id>` is the DEFAULT view and the one the console asks for: that note's neighbourhood, `?depth=` hops out (1-3, clamped), undirected because what links here is half of what a reader wants. With no `?note=` it answers the whole team, isolated notes included. The node set is capped: `truncated` says some were left out and `reason` says which bound was reached (`cap` for a team larger than the picture, `neighbourhood` for a walk that filled it, `scan` for the link window). A target that resolves to no note is a node of its own carrying the text its author typed, so a note nobody has written yet is visible as the thing several notes point at; a target two notes share resolves to neither, so it is only counted, in `ambiguous`. An edge whose other end the caller may not read is simply absent, exactly as it is on the links read. The notes graph is the team's own authored links and is NOT joined to the knowledge graph.")
   ;; above the `:id` patterns: first match wins in list order
   (R "GET" "/api/notes/tidy" 'notes-tidy #:perm "notes:read"
      #:returns (answers 200 "unlinked:[object] broken:[object] unlinked_total:integer broken_total:integer notes:integer truncated:boolean")
      #:doc "Two lists for keeping a team's notes connected. `unlinked` is the notes that link to no note and that no note links to; `broken` is the links whose target resolves to nothing, each with the note that carries it and a `reason` of `missing` or `ambiguous`. Both are resolved for the caller, as the links panel does, so a link to a note the caller may not read is reported as `missing` and a link from one counts for nothing. A link to a document or a bookmark does not take a note off the unlinked list. Each list holds at most 100 entries and the `_total` beside it says how many there are. When the team has more links than one read scans, `truncated` is true, `unlinked` is null and `broken` may be short.")
   (R "POST" "/api/notes/:id/share" 'notes-share #:perm "notes:manage" #:scope 'resource
      #:body (shape "user_id permission?" 'permission "notes:read unless given")
      #:returns (answers 200 "shared:boolean")
      #:doc "Share a note with a user (owner, or notes:manage). The permission granted must be a notes:* one.")
   (R "POST" "/api/notes/:id/autotag" 'notes-autotag #:perm "notes:write" #:scope 'resource #:doc "Ask the model for topic tags for one note, in the note's own language, and ADD them to it (#245). Existing tags are never removed. Answers `added` and, separately, `dropped` — a tag the model proposed that is not a usable tag. One model call, metered against the team.")
   ;; ABOVE `/api/notes/:id`, because first match wins in list order and that
   ;; pattern would otherwise swallow it — the lesson `/api/reviews/stats` paid.
   (R "GET" "/api/notes/:id/links" 'note-links #:perm "notes:read" #:scope 'resource
      #:returns (answers 200 "links:[NoteLink] backlinks:[object]")
      #:doc "What this note links to, and what links to it (#246). `links` is outgoing in the order they appear in the body; `backlinks` is the same table read in reverse. A link to a note that is not there is reported broken, with the target as written and a reason (`missing`, or `ambiguous` when two notes share that title). A link whose other end the caller may not read is simply absent — it is never reported, because saying one was withheld would be an existence oracle on somebody's private note.")
   (R "GET" "/api/notes/:id" 'notes-get #:perm "notes:read" #:scope 'resource
      #:query (list (opt "as" "string" "`org` answers the note as an .org file instead of JSON"))
      #:returns (answers 200 "Note")
      #:doc "One note. `?as=org` answers it as an org FILE instead — `#+TITLE:` and `#+FILETAGS:` composed in front of the body, as an attachment. The body round-trips byte for byte through `POST /api/notes/import`. Any format is exportable: a Markdown note in an org envelope is still a readable file, and refusing would make \"give me this note as a file\" depend on a declaration that says nothing about whether somebody wants one.")
   (R "PUT" "/api/notes/:id" 'notes-update #:perm "notes:write" #:scope 'resource #:body (body-object (hasheq 'title (of "string") 'body (of "string") 'visibility (of "string") 'format (of "string") 'template (of "boolean") 'tags (array-of (of "string"))))
      #:returns (answers 200 "Note")
      #:doc "Update a note. `template` (true or false) marks or unmarks the note as a template; leaving it out changes nothing.")
   (R "DELETE" "/api/notes/:id" 'notes-delete #:perm "notes:delete" #:scope 'resource
      #:returns (answers 200 "deleted:boolean")
      #:doc "Delete a note.")

   ;; ---- AI: chat, agent, translation ---------------------------------------------------
   (R "POST" "/api/ai/echo" 'ai-echo #:perm "chat:use" #:doc "A metered no-model echo, for exercising quotas.")
   (R "POST" "/api/ai/chat" 'ai-chat #:perm "chat:use" #:feature "chat"
      #:body (shape "prompt:string|[object] executor?:string|null response_format?:object|null redact?:boolean redact_detectors?:[string] redact_terms?:[string]" 'prompt "Text, or a list of `{type: \"text\", text}` and `{type: \"image_url\", image_url}` parts" 'executor "Which model backend to use. Naming one needs `instance:manage`" 'response_format "`{type: \"json_object\"}`, or `json_schema` with a schema the answer must match" 'redact "Replaces names, addresses and the like before the text leaves this server, and puts them back in the answer")
      #:returns (answers 200 "reply tokens_used:integer remaining_tokens:integer|null model:string|null executor concurrent:integer parsed?:any simulated?:boolean redaction?:object fleet_default?:boolean")
      #:doc "One model turn. `prompt` is a string or a list of content parts; `response_format` ({type: text|json_object|json_schema}) rides to the model and the reply is refused if it does not honour it. Quota-admitted (ai.requests, ai.tokens.total), governed by the team's ai.concurrency. Routing to a named executor needs instance:manage; `executor: @fleet` (#173) means ANY live pull worker that can run it, so the queue picks whichever host is free rather than pinning to one. A model named with it must still be one a worker declared, and a fleet request that nothing live can run is refused at once rather than waiting out the dispatch bound. `simulated: true` on the response means NO model answered: TMACH_MODEL_URL is unset and the reply is a deterministic echo of the prompt. The key is absent on a real call. `redact: true` (with `redact_detectors` / `redact_terms`, #91 req 2) builds the request from REDACTED text — identifiers replaced with stable tokens — and puts the values back before the reply is returned; `redaction` on the response says which detectors ran. It takes a STRING prompt: a content-parts prompt may carry an image no detector can read, so that combination is a 400.")
   (R "POST" "/api/ai/chat/stream" 'ai-chat-stream #:perm "chat:use" #:feature "chat"
      #:body (shape "prompt:string|[object] executor?:string|null response_format?:object|null" 'prompt "Text, or a list of `{type: \"text\", text}` and `{type: \"image_url\", image_url}` parts" 'executor "Which model backend to use. Naming one needs `instance:manage`" 'response_format "`{type: \"json_object\"}`, or `json_schema` with a schema the answer must match" )
      #:doc "The same turn as server-sent events, metered at the end. A response_format is judged after the stream ends: the final event carries `parsed`, or `schema_error` when the model did not honour it, and `simulated: true` when no model answered at all. `redact` is REFUSED here rather than ignored (#91, RED-14): a token can be split across two events, so putting the values back would mean buffering the whole answer — use POST /api/ai/chat. `executor: @fleet` is refused here too (#173): a worker answers with a whole reply on a job row, so there is no token stream to forward, and serving the request from this box while naming the fleet would be a misroute that lies about where it ran.")
   (R "POST" "/api/help" 'help #:perm "chat:use"
      #:body (shape "question locale? limit?:integer" 'limit "How many passages to read")
      #:returns (answers 200 "answer:string|null citations:[object] passages:[object] reason:string|null locale asked_locale model:string|null score:number|null scanned:integer tokens:integer invented_citations:[string]")
      #:doc "Ask a question of the instance's own documentation (#183). Answers from the help corpus with citations by file path, or a closed `reason` saying why it could not: `unconfigured` (no TMACH_EMBED_URL), `empty` (nothing ingested — run `telemachus-help ingest`), `locale-empty`, `no-model`, `nothing-relevant` (nothing in the documentation is near the question), `uncited` (the model answered and named no passage, which is usually it declining), `unfocused` (it named EVERY passage it was shown, which distinguishes nothing — measured against a real model, which did exactly that while refusing). Every citation is resolved against the passages actually retrieved, so a path the model invented is dropped and reported. The corpus is the instance's, not a team's, so there is no per-document permission; `chat:use` is here because asking costs one embedding and one completion, charged to `ai.help.total` and `ai.requests` and deliberately NOT to `ai.tokens.total`. `locale` in the body wins over the request's negotiated locale; the response says which locale answered.")
   (R "POST" "/api/agent" 'agent #:perm "chat:use" #:feature "agent"
      #:body (shape "prompt executor?:string|null" 'executor "Which model backend to use. Naming one needs `instance:manage`")
      #:doc "Run the tool-using agent loop over the team's enabled tools; every tool call is RBAC-checked and metered.")
   (R "POST" "/api/translate/catalog" 'translate-catalog #:perm "chat:use" #:feature "translate" #:doc "Translate a whole locale catalog, placeholders preserved.")
   (R "POST" "/api/translate" 'translate #:perm "chat:use" #:feature "translate"
      #:body (shape "text target_lang source_lang? use_glossary?:boolean executor?:string|null" 'target_lang "A language code such as `ja`" 'source_lang "`auto` unless given" 'use_glossary "Follow the team's agreed terms; true unless given")
      #:returns (answers 200 "id result source_text source_lang target_lang model:string|null chunks:integer tokens_used:integer concurrent:integer")
      #:doc "Translate text into a target language, applying the team glossary.")
   ;; ABOVE the bare "/api/translate" POST is not needed — the paths differ by a
   ;; segment — but it sits beside it so the pair reads as one surface.
   (R "POST" "/api/translate/job" 'translate-job #:perm "chat:use" #:feature "translate"
      #:body (shape "text target_lang source_lang? use_glossary?:boolean executor?:string|null" 'target_lang "A language code such as `ja`" 'source_lang "`auto` unless given" 'use_glossary "Follow the team's agreed terms; true unless given")
      #:returns (answers 202 "job_id status sections:integer")
      #:doc "Translate text as a scheduler job instead of inside the request (#233). Answers 202 with the job id and `sections`, the number of model calls the text was planned into; follow it with GET /api/jobs/:id, which carries `progress` once it starts and the translation in its result when it is done, and cancel it with POST /api/jobs/:id/cancel. The pre-flight is the synchronous route's — a text past the cap and an exhausted budget are both refused before a row exists — and the work is metered section by section exactly as the synchronous route meters it, so a run somebody cancels half way has still paid for the half it spent.")
   (R "GET" "/api/translate" 'translate-list #:perm "chat:use"
      #:returns (answers 200 "translations:[object] max_chars:integer")
      #:doc "The team's translation history.")
   (R "POST" "/api/glossary" 'glossary-add #:perm "settings:manage"
      #:body (shape "term translation target_lang")
      #:returns (answers 200 "Glossary")
      #:doc "Add or update a glossary term for a target language.")
   (R "GET" "/api/glossary" 'glossary-list #:perm "chat:use"
      #:returns (answers 200 "glossary:[Glossary]")
      #:doc "The team glossary.")
   (R "GET" "/api/ai/model" 'ai-model
      #:returns (answers 200 "configured:boolean model:string|null url:string|null context:integer max_chars:integer capabilities:object")
      #:doc "Which model is configured (or that the simulated fallback is in use).")
   (R "GET" "/api/model-roles" 'model-roles-get #:doc "Which executor the team's bulk work goes to, per role (utility: knowledge-graph and field extraction, translation drafts), and the instance default.")
   (R "PUT" "/api/model-roles" 'model-roles-put #:perm "settings:manage" #:doc "Set a team's model roles: {roles: {utility: <executor name> | @fleet | null}}. The executor must exist; `@fleet` (#173) sends the role's work to whichever pull worker is free instead of pinning it to one host; null returns to the instance default, then the local model.")
   (R "GET" "/api/executors" 'executors
      #:returns (answers 200 "executors:[Executor] local:object")
      #:doc "The local executor, the env-configured push ones, and the API-created ones (push, or pull with a worker) with health.")
   (R "POST" "/api/executors" 'executor-create #:perm "instance:manage"
      #:body (shape "name mode? url?:string|null model?:string|null key?:string|null capabilities?:object|null org_id?:string|null" 'mode "pull (the host asks for work) or push (this server calls it); pull unless given" 'key "The backend's own API key. Stored, and never shown again")
      #:doc "Create an executor: {name, mode: pull|push, model?, url?, key?, capabilities?, org_id?}. A pull executor's worker token is in this response and never again.")
   (R "DELETE" "/api/executors/:id" 'executor-retire #:perm "instance:manage" #:doc "Retire an executor: its worker token is revoked and any job it holds returns to the queue.")
   (R "GET" "/api/admin/workers" 'admin-workers #:perm "instance:read"
      #:query (list (opt "hours" "integer" "How far back to count, 24 unless given and at most 720"))
      #:doc "The worker fleet (FLEET-2): every executor with its health, what the worker reports, the job it holds, its outcomes and lease expiries over a window (?hours=, default 24), its recent failures — plus the queue: depth by kind, the oldest queued job's age, and how many queued remote jobs NO live executor can run. That last figure is the one a deep queue cannot otherwise explain: a stalled fleet and a busy one look the same from a count. Every number is derived, and a job held by a quota is NOT counted unclaimable — GET /api/jobs already says `waiting` for that. Beside it is `held_by_paused`: queued remote work a matching host could run but has said it is not taking any. It is counted apart from unclaimable because nothing needs buying or clearing, since the host may resume on its own. The two are ordered rather than exclusive, so work nothing can run stays unclaimable however many hosts are paused, and each report names up to twenty of its jobs.")
   (R "GET" "/api/admin/queue/flow" 'admin-queue-flow #:perm "instance:read"
      #:query (list (opt "hours" "integer" "How far back to count, 24 unless given and at most 720"))
      #:doc "Work moving through the AI queue, as figures a picture is drawn from (QVIZ, #184): arrivals, claims and completions bucketed over a fixed minute grid across `?hours=` (default 24, clamped to 720), plus `breakdown` — the four states that partition the queued set, counted in one scan so the bar adds up. Every figure is derived from the job rows themselves, so there is no counter table and no retention setting: how far back it reaches is what your own retention rules already keep. Empty minutes are sent as zeros, because a queue that has STOPPED must not draw like one that is busy. Over 1,440 buckets the bucket widens rather than the window shrinking; `bucket_seconds` says which.")
   (R "GET" "/api/admin/jobs/:id/trail" 'admin-job-trail #:perm "instance:read" #:doc "One job's path through the fleet, oldest first: which machine held each attempt, which let it go and why, and when. Read back from the audit entries the reaper and a release already write — each one written BEFORE the row is re-queued, because the requeue clears `executor_id` and afterwards nothing says which host dropped the work. Three hosts once each and one host three times are different stories and the attempt counter cannot tell them apart. It carries no payload, no result and no error message.")
   (R "GET" "/api/admin/queue" 'admin-queue #:perm "instance:read"
      #:query (list (opt "kind" "string" "Only this kind of job")
                    (opt "status" "string" "Only jobs in this state")
                    (opt "executor" "string" "Only what this worker holds")
                    (opt "team" "string" "Only this team, by id")
                    (opt "limit" "integer" "How many to answer, 50 unless given")
                    (opt "offset" "integer" "How many to skip"))
      #:doc "The queue, job by job, across every team (FLEET-4): each row's age, attempt, holder, lease countdown, and — for a queued one — why the platform is holding it (`waiting`, the same reason GET /api/jobs gives) and whether any live worker can run it at all (`runnable`). Filters `kind`, `status`, `executor`, `team`; pages with `limit` (max 200) and `offset`; `total` is the count for the filter. Asked for `status=queued` the list is the claim's own order, so position 1 really is next — `order` says which ordering you got. It carries no payload and no result: a queue is managed by kind, age, team and holder, and this read crosses every team on the instance.")
   (R "POST" "/api/executors/:id/rotate-token" 'executor-rotate-token #:perm "instance:manage" #:doc "Mint a new worker token for a pull executor (issue #60). The new token is in this response and never again; the one it replaces keeps working for `overlap_seconds`, so the host can be redeployed without a window in which it is dead. For a worker that cannot rotate itself, and for a token believed leaked — unlike the worker's own call this one is never refused for rotating too often.")
   (R "POST" "/api/executors/:id/drain" 'executor-drain #:perm "instance:manage" #:doc "Take a pull executor out of rotation (FLEET-3): it is offered no new work and keeps its token, so it goes on polling and heartbeating and stays visibly alive. Reversible, unlike a retire, which revokes the token. A job it already holds is left running — stopping work in flight is what cancel is for.")
   (R "POST" "/api/executors/:id/resume" 'executor-resume #:perm "instance:manage" #:doc "Put a drained executor back in rotation (FLEET-3). It takes work again on its next claim.")
   (R "POST" "/api/org/executors" 'org-executor-create #:auth 'org-admin #:perm "org:manage" #:doc "Create an executor bound to the caller's company (TEN-2e): offered only to its teams.")
   (R "POST" "/api/workers/claim" 'worker-claim #:perm "jobs:execute" #:doc "A pull worker claims the next remote job it can run: {kinds, models, max_wait}; 204 when nothing. The job carries a lease and a claim_token, which every later write about it must carry back.")
   (R "POST" "/api/workers/state" 'worker-state #:perm "jobs:execute" #:doc "A pull worker reports what it is doing: {state} — ready, busy or paused. The one channel a worker with no job can use: a drained host has stopped claiming and holds nothing to heartbeat, so without this its silence is indistinguishable from a fault. `state` is also accepted on claim and heartbeat, so the normal loop needs no extra request; a call that names none leaves the stored state alone.")
   (R "GET" "/api/workers/token" 'worker-token-get #:perm "jobs:execute" #:doc "What this worker's own credential is doing (issue #60): {expires_at, rotate, overlap_seconds, ttl_seconds}. `rotate` is the platform's answer, so every worker takes the same decision and the window can change without redeploying a fleet; a worker checks this periodically and acts on the one boolean. It is a read rather than a field on the claim because an idle worker's claim answers 204, which carries no body — and a host with no work whose token lapses tonight is exactly the one that needs telling.")
   (R "POST" "/api/workers/token" 'worker-token-rotate #:perm "jobs:execute" #:doc "Trade the token this worker is holding for the next one (issue #60): {token, expires_at, overlap_seconds}. The warrant is the credential it already holds, as for PULL-9's read and PULL-13's write. The old token keeps working for the overlap, so a worker must PERSIST the new one before using it — one that cannot persist it must not rotate, or it will stop when the overlap ends. Rotating twice inside five minutes is a 429 with Retry-After.")
   (R "POST" "/api/workers/jobs/:id/heartbeat" 'worker-heartbeat #:perm "jobs:execute" #:doc "Extend the lease on a job this worker holds: {claim_token}, the token the claim returned. A missing or stale token is a 409.")
   (R "POST" "/api/workers/jobs/:id/complete" 'worker-complete #:perm "jobs:execute" #:doc "Post a result: {result, claim_token}. Accepted only from the current lease holder AND the attempt the token names (a lapsed attempt cannot land on the one that replaced it); validated by the kind.")
   (R "POST" "/api/workers/jobs/:id/fail" 'worker-fail #:perm "jobs:execute" #:doc "Report a failure: {error, claim_token}. Accepted only from the current lease holder and that attempt.")
   (R "POST" "/api/workers/jobs/:id/release" 'worker-release #:perm "jobs:execute" #:doc "Hand a job back WITHOUT spending an attempt (issue #61): {claim_token, reason?} — busy, unsupported or shutdown; anything else is recorded as `other` rather than refused, since the worker has already said it cannot run the job. It goes straight back to the queue and any other worker may take it at once, while the releasing executor is not offered it again for 30 seconds — the bound on a release loop, which the untouched attempt counter cannot provide. Past 10 releases the job fails instead, naming the hosts that let it go: work no worker will run needs a person.")
   (R "POST" "/api/workers/jobs/:id/document" 'worker-document #:perm "jobs:execute" #:doc "Read a document THIS job names: {object, claim_token, version?, as?}. Three conditions, no new authorization code — the caller holds this attempt, the object id appears in the job's own payload, and the read happens as the job's user so visibility, grants and the org gate all apply. `as: \"bytes\"` (base64, capped at TMACH_MAX_UPLOAD) or `as: \"text\"`, where a scan answers {text: null, reason: \"needs-ocr\"}.")
   (R "POST" "/api/workers/jobs/:id/derive" 'worker-derive #:perm "jobs:execute" #:doc "Write a document DERIVED from one THIS job names (issue #62): {source, key, bytes_b64, claim_token, content_type?, filename?}. The write counterpart of the read above, under the same three conditions — the caller holds this attempt, `source` appears in the job's own payload, and the write happens as the job's user, so files:write, the storage quotas and the org gate all apply. The output takes the source's visibility and then its grants, is marked derived so an opted-in trigger cannot fire on a worker's own output, and is capped at TMACH_MAX_UPLOAD: a worker is not a way past the front door's ceiling. There is deliberately no standalone put — an output anchored to nothing would make the worker token a key to the team's repository.")

   ;; ---- quotas, tools, tokens, search, audit, jobs -------------------------------------
   (R "GET" "/api/usage" 'usage
      #:returns (answers 200 "team_id quota:[Budget] held:object|null")
      #:doc "The team's quota dimensions with used, limit, remaining and the window's reset time, plus `held` naming the limit that is currently holding the team's queued jobs (null when none is).")
   (R "POST" "/api/quota" 'quota-set #:perm "quota:manage" #:body (body-object (hasheq 'dimension (of "string") 'limit (of "integer") 'window (of "string")) #:required '("dimension" "limit")) #:doc "Set a quota limit for the caller's team (dimension, limit, window). `quota:manage` and NOT `instance:manage` (issue #113): a team owner sets their own team's limit, and an org admin may too, because the company's own limit still caps whatever a team asks for (admission takes the org decision first). A team ADMIN deliberately does not hold it — spending is the steward's call.")
   (R "GET" "/api/tools" 'tools-list
      #:returns (answers 200 "tools:[Tool]")
      #:doc "Every registered tool with its permission, source and per-team enabled state.")
   (R "POST" "/api/tokens" 'tokens-create #:perm "settings:manage" #:body (body-object (hasheq 'name (of "string") 'scopes (array-of (of "string")) 'ttl (of "number" "string" "null")))
      #:returns (answers 201 "id name token scopes:[string] expires_at:string|null")
      #:doc "Issue an API token, optionally scoped, with a ttl in seconds (default 90 days; \"never\" for a long-lived machine token); the raw token is shown once.")
   (R "GET" "/api/tokens" 'tokens-list #:perm "settings:manage"
      #:returns (answers 200 "tokens:[Token]")
      #:doc "The team's API tokens.")
   (R "DELETE" "/api/tokens/:id" 'tokens-revoke #:perm "settings:manage"
      #:returns (answers 200 "ok:boolean id")
      #:doc "Revoke an API token.")
   (R "GET" "/api/search" 'search #:feature "search"
      #:query (list (opt "q" "string" "What to look for, two characters or more")
                    (opt "semantic" "boolean" "1 also searches by meaning. It uses a model, so it counts against the team's budget")
                    (opt "scope" "string" "`org` reads every team in your company that you may read; otherwise your own team"))
      #:returns (answers 200 "query results:[SearchHit] content_search:boolean semantic?:boolean semantic_reason?")
      #:doc "Search notes, repository objects (key, filename, extracted text) and knowledge-graph entities; every row filtered by can?; ?scope=org spans the company's teams for an org_reader; ?semantic=1 also returns passages found by meaning, which costs an embedding request and needs chat:use.")
   ;; ---- outbound webhooks (#85) ---------------------------------------------------------
   (R "GET" "/api/webhooks" 'webhooks-list #:perm "webhooks:manage"
      #:returns (answers 200 "webhooks:[Webhook] events:[string] max_attempts:integer")
      #:doc "The team's outbound webhook subscriptions, plus the closed list of event names a subscription may filter on and how many delivery attempts a dead letter takes. A secret is never in a listing.")
   (R "POST" "/api/webhooks" 'webhooks-create #:perm "webhooks:manage"
      #:body (shape "url events? description?:string|null" 'events "Names separated by commas, or `*` for all")
      #:returns (answers 201 "webhook:Webhook secret secret_note")
      #:doc "Subscribe to events: `url` (http(s)) and `events` — `\"*\"` or a comma-separated subset of the names `GET /api/webhooks` lists. An unknown event name is refused rather than stored, because a subscription that silently never fires is worse than one that was rejected. The signing secret is in the reply and is SHOWN ONCE; rotate to replace it.")
   (R "GET" "/api/webhooks/:id" 'webhook-get #:perm "webhooks:manage" #:doc "One subscription. Another team's id is a 404, not a 403.")
   (R "PATCH" "/api/webhooks/:id" 'webhook-patch #:perm "webhooks:manage"
      #:body (shape "url? events? active?:boolean description? rotate?:boolean" 'rotate "true makes a new secret and answers it once")
      #:returns (answers 200 "webhook:Webhook secret? secret_note?")
      #:doc "Change `url`, `events`, `active` or `description`, and with `{\"rotate\": true}` mint a new signing secret — shown once, and the previous one immediately signs nothing. Validated as the subscription would be, so a patch cannot reach a state a create could not.")
   (R "DELETE" "/api/webhooks/:id" 'webhook-delete #:perm "webhooks:manage"
      #:returns (answers 200 "ok:boolean")
      #:doc "Delete a subscription and its delivery history. The audit entries survive.")
   (R "POST" "/api/webhooks/:id/ping" 'webhook-ping #:perm "webhooks:manage"
      #:returns (answers 200 "delivery_id outcome delivery:Delivery|null")
      #:doc "Deliver a `ping` event to this subscription NOW, synchronously, and answer with what happened. The way to check a receiver's signature verification before a real event depends on it. Refused with 409 if the subscription is inactive or does not subscribe to `ping`.")
   (R "GET" "/api/webhooks/:id/deliveries" 'webhook-deliveries #:perm "webhooks:manage"
      #:query (list (opt "status" "string" "pending, delivered or dead (gave up); all unless given"))
      #:returns (answers 200 "deliveries:[Delivery]")
      #:doc "This subscription's delivery attempts, newest first: status (`pending`/`delivered`/`dead`), attempt count, the last response code, the last error, the latency, and when the next attempt is due. `?status=dead` is the dead-letter list.")
   (R "POST" "/api/deliveries/:id/redeliver" 'delivery-redeliver #:perm "webhooks:manage" #:doc "Send a dead or delivered event again. The attempt count is reset — an operator redelivering has made a decision, and one attempt out of ten already spent would make the lever useless. The delivery id does NOT change, so a receiver that already applied it recognises the idempotency key.")

   ;; ---- email delivery and notifications ------------------------------------------------
   ;; The transport is the OPERATOR's and a team configures nothing about it
   ;; (MAIL-3): a team-chosen SMTP host is an SSRF primitive and `from_address` is
   ;; the instance's own identity. The READ is `instance:read` and the WRITE is
   ;; `instance:manage` — #124's split, so a monitoring credential can watch the
   ;; dead-letter count without being able to rewrite the relay's password.
   (R "GET" "/api/email-transport" 'email-transport-get #:perm "instance:read" #:doc "The instance's email transport, the closed list of security modes, and the notification categories. The PASSWORD is never in a read — `has_password` says whether one is stored. `null` means no transport is configured, which is what makes email off by default: nothing is queued and nothing is sent.")
   (R "PUT" "/api/email-transport" 'email-transport-put #:perm "instance:manage" #:doc "Configure the transport: `host`, `port`, `security` (`none`/`starttls`/`tls`), `from_address`, and optionally `username`, `password`, `from_name`, `base_url` and `active`. It is a WHOLE-DOCUMENT write, so send every field you mean to keep — a request carrying only `host`, `port` and `from_address` clears `from_name` and `base_url`, and losing `base_url` silently breaks the link in every notification afterwards. The ONE exception is the password: an absent one leaves the stored one alone, because it is the one field a caller cannot read back and therefore cannot round-trip. An explicit null clears it. `base_url` is this console's own external URL and is what makes a notification's link work — it cannot be guessed, because the Host header belongs to a caller and a notification is composed by a sweep with no request in sight. The security mode is STORED rather than inferred from the port: 587-with-implicit-TLS and 465-with-STARTTLS both exist, and guessing wrong fails as a hang.")
   (R "DELETE" "/api/email-transport" 'email-transport-delete #:perm "instance:manage" #:doc "Remove the transport entirely, which is the only way back to the state the instance shipped in — `active: false` is still a configured transport.")
   (R "POST" "/api/email-transport/test" 'email-transport-test #:perm "instance:manage" #:doc "Send one message to `to`, NOW, synchronously, and answer with what happened. A transport nobody can test is a transport nobody trusts, and an operator who has just typed a password needs to know before anybody's notification depends on it. It answers 200 even when the relay refused: the test ran, and whether the relay answered is in the body — a 502 would be this instance claiming somebody else's failure as its own. The outcome is recorded on the transport and as a settled delivery, so a failed test is a dead letter with the relay's own words on it rather than a toast that scrolled away.")
   ;; ---- the inbound mailbox (MAIL-IN) ---------------------------------------
   ;; ONE OPTIONAL MAILBOX, TWO CONSUMERS. A bounce report and a reply are both
   ;; "mail that comes back", so they share one mailbox, one credential and one
   ;; poller. An instance may run neither, one, or both, and the shipped state is
   ;; `none` — an upgrade must not start reading a mailbox.
   (R "GET" "/api/email-inbound" 'email-inbound-get #:perm "instance:read" #:doc "The inbound mailbox: its mode (`none` or `imap`), the two consumer switches, the stored UID position, the last poll and its error, and the closed vocabularies beside the row so a console card holds no second copy. The password is never in this reply.")
   (R "PUT" "/api/email-inbound" 'email-inbound-put #:perm "instance:manage" #:doc "Configure the inbound mailbox as a whole document: {mode, host?, port?, security?, username?, password?, folder?, consumers?, active?}. An absent password leaves the stored one alone, so an edit to the folder cannot silently clear the credential, and an absent `active` leaves the stored switch alone for the same reason: a document that omits it must not stop a poller that is running, because mail arriving while nothing reads it is the one failure nobody sees. `active: false` is how it is stopped. `consumers` is `{bounces, messages}`, both default to off, and a consumer that is off is not run: a mailbox read for bounces never spends a reply token, and one read for replies never suppresses a contact.")
   (R "DELETE" "/api/email-inbound" 'email-inbound-delete #:perm "instance:manage" #:doc "Remove the inbound mailbox, which is the only way back to the state the instance shipped in. A `PUT` with `active: false` is still a configured mailbox.")
   (R "GET" "/api/email-notify" 'email-notify-get #:perm "instance:read" #:doc "Which notification categories this instance sends, the closed category list, the events each one covers, and what they resolve to for the caller. ABSENCE MEANS OFF at this layer, unlike a feature switch: a notification governs whether the instance sends mail to people, and the behaviour that already existed is sending none — so an operator names the categories their instance sends.")
   (R "PUT" "/api/email-notify" 'email-notify-put #:perm "instance:manage" #:doc "Set the categories this instance sends, as a whole document (`{\"workflows\": true}`). There is no per-category route at this tier, so send every category you mean to keep: a request carrying only the switch that moved would wipe the others, silently. An unknown category is refused rather than stored.")
   (R "GET" "/api/org/email-notify" 'org-email-notify-get #:perm "org:read" #:doc "Which categories this company has turned off for its own people, plus the instance's document read-only. An org may TIGHTEN and may never loosen — a company admin cannot turn on what the instance has not enabled, so there is nothing to offer them there." #:feature #f)
   (R "PUT" "/api/org/email-notify" 'org-email-notify-put #:perm "org:manage" #:doc "Turn a category off for this company (`{\"documents\": false}`). Only `false` means anything: absence is \"this layer does not object\".")
   (R "GET" "/api/email-prefs" 'email-prefs-get #:doc "The caller's OWN notification address and per-category choices — their own rows, so no permission. Each category carries `disabled_by` when it is off, naming the layer that decided it (`instance`, `org` or `user`), because \"why am I not getting these\" with three documents to diff by hand is a poor answer.")
   (R "PUT" "/api/email-prefs" 'email-prefs-put #:doc "Turn one category on or off for the caller: `category` and `enabled`. A person may always turn one OFF, including one every layer above them allows, and that choice survives the layer above being switched back on — an opt-out is a standing instruction. Nobody below the instance may turn one on. \"On\" removes the row rather than storing a positive, because absence already means \"I have not objected\".")
   (R "PUT" "/api/email-address" 'email-address-put #:doc "Claim `address` as the caller's notification address. It is NOT used until it has answered: this sends the one message this platform sends to an unconfirmed address, and the token is in that message and not in this reply — returning it would let anyone who can set an address confirm it without holding the mailbox. A working verified address is left in place until the new one is confirmed, so a typo does not silence somebody. `queued` is false when the instance has no transport, and the note says so rather than reporting success.")
   (R "DELETE" "/api/email-address" 'email-address-delete #:doc "Remove the caller's address and withdraw any pending confirmation. Mail stops at once. There is deliberately no \"keep the address but stop the mail\" here — that is what the per-category preferences are for, and two ways to say one thing is how they come to disagree.")
   (R "POST" "/api/email-address/verify" 'email-address-verify #:doc "Confirm an address with the `token` from its message. AUTHENTICATED, deliberately: the obvious shape is an unauthenticated GET on a link, and this platform has kept a no-cookie JSON API precisely so no GET mutates anything — so the link opens the console and the console posts the token with the caller's bearer. Holding the token is therefore not enough; it has to be the account that asked. A bad token and an expired one are one answer, because whether a token was ever real is not a question to answer to somebody holding a guess.")
   ;; TWO SETS, not one with a `?scope=`, because the dispatcher pre-checks the
   ;; permission a role-scoped route DECLARES: a single route declaring
   ;; `webhooks:manage` is refused for a token scoped to `instance:read` before
   ;; the handler can read a query parameter, which would make the operator's
   ;; view unreachable for exactly the monitoring credential #124 split that
   ;; permission out for. `/api/jobs` and `/api/admin/queue` are two routes for
   ;; the same reason (FLEET-2).
   (R "GET" "/api/email-deliveries" 'email-deliveries #:perm "webhooks:manage"
      #:query (list (opt "status" "string" "pending, sent or dead (gave up); all unless given")
                    (opt "limit" "integer" "How many to answer, 50 unless given"))
      #:doc "The team's email deliveries, newest first: recipient, category, event, status (`pending`/`sent`/`dead`), attempts, the relay's last reply and when the next attempt is due. `?status=dead` is the dead-letter list. The BODY is not in a listing: a dead-letter list answers \"what is failing and why\", and a page of message bodies is not that. The two transactional messages — a confirmation and a transport test — belong to no team and are invisible here by construction; `GET /api/admin/email-deliveries` is the operator's view.")
   (R "GET" "/api/email-deliveries/:id" 'email-delivery-get #:perm "webhooks:manage" #:doc "One delivery WITH the message exactly as it would go out — the \"show me what you sent\" case. Another team's id is a 404, not a 403.")
   (R "POST" "/api/email-deliveries/:id/redeliver" 'email-delivery-redeliver #:perm "webhooks:manage" #:doc "Send a dead letter again. The attempt count is RESET — an operator redelivering has made a decision, and one attempt out of ten already spent would make the lever useless. The delivery id does not change, so the Message-ID is the same and a relay that already accepted it recognises it.")
   (R "GET" "/api/admin/email-deliveries" 'admin-email-deliveries #:perm "instance:read"
      #:query (list (opt "status" "string" "pending, sent or dead (gave up); all unless given")
                    (opt "limit" "integer" "How many to answer, 50 unless given"))
      #:doc "Every email delivery on the instance, newest first, including the two transactional messages — a confirmation and a transport test — which belong to no team. `?status=dead` is the dead-letter list an operator watches. `instance:read` rather than `:manage`, so a monitoring credential can see that mail is failing without being able to rewrite the relay's password.")
   (R "GET" "/api/admin/email-deliveries/:id" 'admin-email-delivery-get #:perm "instance:read" #:doc "One delivery on the instance, WITH the message exactly as it would go out. The transactional messages are reachable only here, because they have no team.")
   (R "POST" "/api/admin/email-deliveries/:id/redeliver" 'admin-email-delivery-redeliver #:perm "instance:manage" #:doc "Send any dead letter again, including one that belongs to no team. `instance:manage`, not `:read` — this one WRITES, which is the whole of #124's split.")

   ;; ---- external feeds (#114) -----------------------------------------------------------
   (R "GET" "/api/feeds" 'feeds-list #:perm "feeds:manage" #:doc "The team's configured external feeds, plus the closed list of feed kinds this build can pull and the ways a credential may be presented. A secret is never in a read: a row answers `has_secret`, and `polling` says whether anything fetches this feed on a timer yet.")
   (R "POST" "/api/feeds" 'feeds-create #:perm "feeds:manage" #:doc "Configure a feed: `slug` (the key prefix pulled items land under), `kind`, `url`, and optionally `auth` with its `secret` — `bearer`, `header` or `query`, the last because a great many real sources authenticate that way and refusing it only pushes the token into the URL, unsealed. The secret is sealed at rest and rotated by `telemachus-secrets rewrap`. `user_id` is the team member a pull acts as and defaults to the caller; somebody outside the team is refused, because a feed cannot act as them.")
   (R "GET" "/api/feeds/:id" 'feed-get #:perm "feeds:manage" #:doc "One feed. Another team's id is a 404, not a 403.")
   (R "PATCH" "/api/feeds/:id" 'feed-patch #:perm "feeds:manage" #:doc "Change any of `slug`, `name`, `kind`, `url`, `auth`, `auth_name`, `secret`, `user_id` or `active`. Validated as the feed would be, so a patch cannot reach a state a create could not: switching to `bearer` in the request that supplies the secret is accepted, switching without one is refused. A `null` secret clears the stored credential.")
   (R "DELETE" "/api/feeds/:id" 'feed-delete #:perm "feeds:manage" #:doc "Delete a feed's configuration. Anything it already pulled is an ordinary repository document and is untouched — deleting the feed is not a retraction of its items.")
   (R "POST" "/api/feeds/:id/probe" 'feed-probe #:perm "feeds:manage" #:doc "Fetch the feed's URL once, now, with its credential, and answer what happened: the status, whether the body parsed as JSON, and how many bytes came back. Nothing is stored but the outcome — no document is created, so this is safe to run while configuring. A wrong credential shows up here as the source's own 401 rather than as silence on a timer. The recorded error names the host, the path and the status and never the query string, a header or the body."
)
   (R "POST" "/api/feeds/:id/poll" 'feed-poll #:perm "feeds:manage" #:doc "Poll the feed NOW, synchronously, and land what it returns as repository objects under `feeds/<slug>/<external-id>.json` — the item's own payload as the body and the item's title in the version's filename, so it is searchable. Answers what happened: requests made, items seen, created, updated, unchanged, skipped, and the cursor it advanced to. An UNCHANGED item writes no new version (the dedup hash is over the bytes this instance would store, not over the source's `updated_at`), and the cursor only advances over items that actually landed, so a refused write is re-read rather than skipped. Bounded to ten requests because it runs on a request thread; the scheduled poll is the same work in a job, where the lease and cancellation apply. 400 for a kind this build can probe but not poll, for a feed whose user has left the team, and when the item fields would exceed the forty a team may define. `feed.fetches` is charged per REQUEST, not per item — the dimension protects the source's rate limit as much as this instance.")

   ;; ---- the research archive (#191 slice 1) ---------------------------------------------
   (R "GET" "/api/research" 'research-list #:perm "research:use"
      #:returns (answers 200 "sources:[Bookmark]")
      #:doc "The team's bookmarked URLs: the URL as pasted and its canonical form, the archived document's key and id, what the last fetch was (status, content type, digest, bytes) and when it last worked. `archived` is derived from whether there is a document behind the row, never stored. A fetch failure is reported as the host, the path and the status — never the query string, a header or the body.")
   (R "POST" "/api/research" 'research-create #:perm "research:use"
      #:body (shape "url title?:string|null note?:string|null fetch?:boolean" 'fetch "false saves the address without reading the page")
      #:returns (answers 201 "source:Bookmark fetched:object|null")
      #:doc "Bookmark a URL and archive the page behind it: `url`, and optionally `title` and `note`. The bytes become a repository document under `research/<host>/<slug>-<id8>`, so visibility, sharing, keyword search, `?semantic=1`, retention and the cascade delete all apply to it with no further work. The fetch happens NOW unless `fetch: false` — #191's motive is that links rot, and a bookmark whose page was never read is a bookmark of nothing. **A FAILED FETCH STILL LEAVES THE ROW**, with the reason on it, so the bookmark is recorded even when the site is down and a re-fetch can be tried later. Identity is the canonical URL (lower-cased scheme and host, no default port, no fragment, and nothing else normalized) and a duplicate is a 409 rather than a converging create. A credential in the URL is refused: a bookmark is a public page and this row has nowhere to keep one — a page that needs a credential is a FEED. The fetch is `'untrusted` egress and there is no way to ask for anything else, not even as an operator, so private address space is refused by name.")
   ;; #191. ABOVE `/api/research/:id` with the other literal segments.
   (R "POST" "/api/research/ask" 'research-ask #:perm "research:use"
      #:body (shape "question")
      #:returns (answers 200 "answer:string|null citations:[object] passages:[object] reason:string|null model:string|null score:number|null tokens:integer invented_citations:[string]")
      #:doc "A question answered from the team's bookmarked pages: `question`. The retrieval is the archived pages' embedded passages, through the same per-document `can?` as every other read, and only documents a bookmark owns are offered — the `research/` folder narrows the scan, it does not make a document a bookmark. The answer cites by number, and each citation names the bookmark, its URL, and the archived VERSION it quoted with when that version was fetched, so a reader can open exactly the bytes that were quoted after the live page has changed. The citation rule is in-product help's: a score floor before any model call, a citation to a passage that was not offered is dropped and listed in `invented_citations`, and an answer that cites every passage it was shown has cited nothing. When it cannot answer, `reason` says why: `unconfigured` (no embedding model), `empty` (no bookmarked page has been embedded yet), `nothing-relevant`, `no-model` (the passages come back and nothing composed an answer), `uncited` or `unfocused`. Needs `chat:use` as well, because the question is embedded and then answered: one request and the completion's tokens on `ai.tokens.total`, checked before anything is spent.")
   ;; RG-12. ABOVE `/api/research/:id`, or that pattern reads `refetch` as a bookmark id.
   (R "GET" "/api/research/refetch" 'research-refetch-get #:perm "research:use" #:doc "Whether this team's bookmarks are re-fetched on a timer, and how: `enabled`, and when it is, `every_seconds` with the next and last run. Also the bounds that apply — the shortest interval, how many bookmarks one run fetches, and the delay and cap per host. It is off unless a team turns it on, and `enabled` is read off the schedule that fires it, so it cannot say on with nothing running.")
   (R "PUT" "/api/research/refetch" 'research-refetch-put #:perm "jobs:schedule" #:doc "Turn scheduled re-fetching on, retune it, or turn it off: `every_seconds`, or `null` for off. Each run takes the bookmarks whose last fetch is at least that old, stalest first, up to a fixed number per run. It waits between two requests to the same host and sends one host only a few per run. Requests are conditional, so an unchanged page costs its site a 304, and unchanged bytes write no new version. Every fetch acts as the bookmark's own user, is the same untrusted egress as a manual fetch, and is charged to `research.fetches` before it is sent; a spent budget stops the run. The shortest interval is one hour. `robots.txt` is not consulted.")
   (R "GET" "/api/research/:id" 'research-get #:perm "research:use"
      #:returns (answers 200 "Bookmark")
      #:doc "One bookmark. Another team's id is a 404, not a 403.")
   (R "DELETE" "/api/research/:id" 'research-delete #:perm "research:use"
      #:returns (answers 200 "ok:boolean")
      #:doc "Forget the bookmark. The ARCHIVED DOCUMENT is untouched — deleting the bookmark is not a retraction of the page, exactly as deleting a feed is not a retraction of its items. Somebody who wants the bytes gone deletes the document, which is where the cascade, the blob release and the storage refund live.")
   (R "GET" "/api/research/:id/entities" 'research-entities #:perm "research:use" #:doc "The knowledge-graph entities the bookmark's archived page mentions, each with how often. The page carries its own visibility, so this is checked against the caller's right to READ it as well as against `research:use`: `reason` says `not-archived` when there is no page yet and `unreadable` when the page is not the caller's to read, and is absent otherwise. `extracted` says whether the current version has been through Index Knowledge, which is what separates an empty list meaning \"nothing found\" from one meaning \"not read yet\".")
   (R "GET" "/api/research/:id/notes" 'research-notes #:perm "research:use"
      #:returns (answers 200 "source_id notes:[Citation]")
      #:doc "The notes that cite this bookmark with a `[[bookmark:…]]` link, by its id or by any URL with the same canonical form. Only notes the caller may read are listed, and nothing counts the others.")
   (R "POST" "/api/research/:id/fetch" 'research-fetch #:perm "research:use" #:doc "Fetch the page again, now, and store it as a NEW VERSION OF THE SAME KEY. That is the whole of the permanence answer: blobs are keyed by SHA-256 and an object is a sequence of versions, so the bytes from every earlier fetch stay addressable and \"what did this page say when I bookmarked it\" is a version read. Identical bytes dedup to the same blob, so re-fetching a stable page costs a version row and no storage; `unchanged` says which happened, computed against the digest held before this fetch. The key is composed once, on the first fetch, and reused for ever — a page that later answers as a PDF becomes a new version under the key it already had rather than starting a second archive nobody can diff against the first. `research.fetches` is charged per REQUEST and BEFORE the request, so a source that hangs or refuses still costs what it cost: metering only successes would make a failing bookmark free to hammer somebody's site.")
   (R "GET" "/api/audit" 'audit #:perm "settings:manage" #:doc "The team's recent audit events.")
   (R "GET" "/api/model-requests" 'model-requests #:perm "audit:read"
      #:query (list (opt "executor" "string" "Only requests to this backend")
                    (opt "limit" "integer" "How many to answer, 100 unless given")
                    (opt "offset" "integer" "How many to skip"))
      #:doc "The team's model requests: executor, transport, model, backend host, whether it was off this box, what it declared about content logging, a keyed digest of the prompt, token count, whether it was a chat or an embedding call, the job it served and the outcome. Never the prompt text. A call served by a pull worker leaves two rows that join on job_id: the route that enqueued the job writes one from the waiting side, so its milliseconds span the queue wait, and the worker's completion writes the other from the job's own start with the tokens the worker reported. job_id is null on a push or stream call, and on a row written before the column existed. Filter with ?executor=, page with ?limit= and ?offset=.")
   (R "POST" "/api/jobs" 'jobs-create #:perm "chat:use"
      #:body (shape "kind payload?:object|null priority?:integer|null idempotency_key?" 'kind "Such as `chat` or `translate`" 'payload "What that kind takes" 'priority "Higher runs first; 0 unless given" 'idempotency_key "Sent again with the same key, the request answers the first result and starts nothing. The `Idempotency-Key` header does the same")
      #:returns (answers 202 "id status idempotent_replay?:boolean")
      #:doc "Enqueue a scheduler job of a registered kind.")
   (R "GET" "/api/jobs" 'jobs-list
      #:returns (answers 200 "jobs:[Job]")
      #:doc "The team's jobs, newest first. A queued job the platform is holding carries `waiting` — {reason: \"quota\"|\"concurrency\", …}; the key is absent when nothing holds it and it is waiting only for a free worker.")
   (R "POST" "/api/jobs/:id/cancel" 'job-cancel
      #:returns (answers 200 "ok:boolean id status")
      #:doc "Cancel a job. Your own, queued or running; somebody else's needs jobs:cancel. A queued job is canceled outright; a running one goes to `canceling` — its result is discarded at once, and it stops holding its team's concurrency slot when the handler actually stops.")
   ;; Above /api/jobs/:id — first match wins in list order, and the bare pattern
   ;; would otherwise swallow this one.
   (R "DELETE" "/api/jobs/:id/content" 'job-purge
      #:returns (answers 200 "ok:boolean id purged:boolean")
      #:doc "Purge a settled job's payload and result, keeping the row. Your own; somebody else's needs jobs:purge. For `infer.chat` and the document pipeline the payload IS the document's text and the result is the model's reply, so this is the lever a caller honouring a deletion request needs. Refused on a queued, running or canceling job — cancel it first, because its payload is the input a handler is about to read. Status, timings, attempt counts and the audit trail all survive; `purged_at` is reported on the job so an empty payload and a purged one can be told apart.")
   (R "GET" "/api/jobs/:id" 'job-get
      #:returns (answers 200 "Job")
      #:doc "One job with its result or error, and `waiting` if the platform is holding it (see GET /api/jobs).")


   ;; ---- recurring work (#135) -----------------------------------------------------------
   ;; A schedule enqueues an ordinary job, so everything below the enqueue —
   ;; admission, the org gate, cancel, the lease, the fence — is the job row's,
   ;; not a second execution path's.
   (R "GET" "/api/schedules" 'schedules-list #:perm "jobs:schedule"
      #:returns (answers 200 "schedules:[Schedule] cadences:[string] min_interval_seconds:integer")
      #:doc "The team's job schedules, soonest first. Each carries its cadence, its principal, when it last fired and the job it fired, plus `skipped` and `last_skip_reason` — a tick the platform passed over, because the previous run had not finished (`overrun`) or because the clocks jumped over that local time (`dst-gap`). `cadences` lists the three the build accepts.")
   (R "POST" "/api/schedules" 'schedules-create #:perm "jobs:schedule"
      #:body (shape "kind cadence? interval_seconds?:integer|null at_minute?:integer|null days_of_week?:string|integer|null timezone?:string|null payload?:object|null name?:string|null paused?:boolean priority?:integer requirements?:object" 'cadence "interval, daily or weekly" 'at_minute "Minutes after midnight, for daily and weekly" 'days_of_week "Such as `1,3,5`; Sunday is 0" 'timezone "An IANA name such as `Asia/Tokyo`")
      #:returns (answers 201 "Schedule")
      #:doc "Create a job schedule: `kind` (a registered job kind) plus a cadence. `interval` wants `interval_seconds` (at least 60); `daily` and `weekly` want `at_minute` (the whole minute of the local day, 0 to 1439) and a `timezone`, which defaults to the caller's own; `weekly` also wants `days_of_week`, a comma-separated set of 0-6 with Sunday as 0. Optionally `payload`, `requirements`, `priority`, `name` and `paused`. The first firing is never immediate. The timezone is stored ON the schedule rather than resolved from its owner when it fires: a schedule is a standing instruction, and if its author travels and changes their profile, \"07:00 before the morning meeting\" must not silently move for everybody else. The schedule runs as the CALLER, whose authority every job it fires then spends — an unknown kind is refused here rather than enqueueing work nothing can run, for ever.")
   (R "GET" "/api/schedules/:id" 'schedule-get #:perm "jobs:schedule"
      #:returns (answers 200 "Schedule")
      #:doc "One job schedule. Another team's id is a 404, not a 403.")
   (R "PATCH" "/api/schedules/:id" 'schedule-patch #:perm "jobs:schedule"
      #:body (shape "cadence? interval_seconds?:integer|null at_minute?:integer|null days_of_week?:string|integer|null timezone?:string|null payload?:object|null name?:string|null paused?:boolean priority?:integer" 'cadence "interval, daily or weekly" 'at_minute "Minutes after midnight, for daily and weekly" 'days_of_week "Such as `1,3,5`; Sunday is 0" 'timezone "An IANA name such as `Asia/Tokyo`")
      #:returns (answers 200 "Schedule")
      #:doc "Retune a schedule: `cadence`, `interval_seconds`, `at_minute`, `days_of_week`, `timezone`, `paused`, `payload`, `priority`, `name`. The schedule is validated AS IT WOULD BE, so switching to `daily` in the same request that supplies `at_minute` is accepted and switching without one is refused — a patch cannot reach a state a create could not. Any change to WHEN recomputes the next firing, rather than firing once at the old time and only then obeying the edit. The PRINCIPAL cannot be patched: changing whose authority a timer spends is a new schedule, not an edit. Resuming a paused schedule moves its next firing forward instead of catching up on every tick it missed.")
   (R "DELETE" "/api/schedules/:id" 'schedule-delete #:perm "jobs:schedule"
      #:returns (answers 200 "ok:boolean")
      #:doc "Delete a job schedule. Jobs it already fired are ordinary jobs and are untouched.")
   ;; ---- document repository -------------------------------------------------------------
   ;; DELETE before GET on the same path is irrelevant (the method is matched too),
   ;; but it sits here so the two /api/repo entries read together.
   (R "DELETE" "/api/repo" 'repo-delete-prefix #:perm "files:delete" #:scope 'resource
      #:query (list (opt "prefix" "string" "Every file whose key starts with this. Required")
                    (opt "confirm" "boolean" "1 deletes. Without it the answer says what would be deleted")
                    (opt "cascade" "boolean" "1 also deletes what was made from them"))
      #:returns (answers 200 "ok:boolean dry_run:boolean deleted:[string] objects:integer freed:integer truncated:boolean prefix")
      #:doc "Delete every object under `?prefix=`, cascading to what each one derived (#86). DRY RUN BY DEFAULT: without `confirm=1` nothing is removed and the reply is the count, the bytes and the ids that WOULD go. An empty or missing prefix is refused rather than read as \"every object in the team\". `?cascade=0` deletes only the listed objects and leaves their derivatives. The objects are found through the caller's own listing, so visibility, grants and the org gate apply exactly as on `GET /api/repo?prefix=`, and each deletion re-runs the per-object permission check.")
   (R "GET" "/api/repo" 'repo-list #:perm "files:read"
      #:query (list (opt "prefix" "string" "Only files whose key starts with this")
                    (opt "immediate" "boolean" "1 leaves out what is inside sub-folders")
                    (opt "shared" "boolean" "1 answers what others have shared with you")
                    (opt "attr" "string" "`name:value`, a field this team defined. Repeat it to ask for several at once")
                    (opt "limit" "integer" "How many to answer, 100 unless given")
                    (opt "offset" "integer" "How many to skip")
                    (opt "scope" "string" "`org` reads every team in your company that you may read; otherwise your own team"))
      #:returns (answers 200 "objects:[File] folders:Folders|null usage:object")
      #:doc "List repository objects by ?prefix=, paged; ?shared=1 lists only what the caller holds a live grant on and does not own; ?scope=org spans every team in the company (TEN-2h); ?attr=key:value narrows to objects whose team-defined metadata matches, repeatable (LAY-4); ?immediate=1 lists only what sits directly under the prefix rather than its whole subtree. `folders` carries the paths directly under the prefix — derived from the keys that exist, filtered to what the caller may read, and absent for ?shared=1, where a grant is not tree-shaped (#239).")
   (R "POST" "/api/repo-obj/:id/share" 'repo-share #:perm "files:manage" #:scope 'resource
      #:body (shape "principal_type? principal_id? user_id? capability? expires_at?:string|integer|null" 'principal_type "user or team" 'principal_id "Who to share with; `GET /api/share-targets` lists them" 'user_id "A shorter way to name one person" 'capability "view, edit or manage; view unless given" 'expires_at "ISO 8601 or seconds since 1970; never unless given")
      #:returns (answers 200 "ok:boolean grants:[Grant]")
      #:doc "Share with a user or a team in the org: {principal_type, principal_id, capability: view|edit|manage, expires_at?}. {user_id} still means view.")
   (R "POST" "/api/repo-obj/:id/unshare" 'repo-unshare #:perm "files:manage" #:scope 'resource
      #:body (shape "principal_type? principal_id? user_id?")
      #:returns (answers 200 "ok:boolean grants:[Grant]")
      #:doc "Revoke every grant a principal holds on the object.")
   (R "GET" "/api/repo-obj/:id/grants" 'repo-grants #:perm "files:manage" #:scope 'resource
      #:returns (answers 200 "grants:[Grant]")
      #:doc "One entry per principal: capability, permissions, granted_by, expiry, expired.")
   (R "GET" "/api/repo-obj/:id/derivations" 'repo-derivations #:perm "files:read" #:scope 'resource
      #:returns (answers 200 "derivations:[object]")
      #:doc "Provenance: what the document was derived from, by which run and step.")
   (R "GET" "/api/repo-fields" 'repo-fields-get #:perm "files:read" #:doc "The team's object metadata fields: what a document may be tagged with (project, location, period, status…). Validation is required/digits/minlength/maxlength, never a regex.")
   (R "PUT" "/api/repo-fields" 'repo-fields-put #:perm "settings:manage" #:doc "Define the team's object metadata fields: {fields: [{key, label, required?, digits?, minlength?, maxlength?, help?}]}. Adding one needs no migration.")
   (R "PATCH" "/api/repo-obj/:id/attributes" 'repo-attributes #:perm "files:read" #:scope 'resource
      #:body (shape "attributes:object" 'attributes "Values by field name. An empty value clears one; fields you leave out are kept")
      #:returns (answers 200 "File")
      #:doc "Set a document's team-defined metadata: {attributes: {key: value}}. Needs files:write ON THE DOCUMENT. A key the team has not defined is refused, not stored; an empty value clears it.")
   (R "GET" "/api/repo-obj/:id/spans" 'repo-spans #:perm "files:read" #:scope 'resource
      #:query (list (opt "at" "integer" "Only what covers this character of the text"))
      #:returns (answers 200 "object_id spans:[object] total:integer")
      #:doc "Where the extracted text came from: page and region per run (LAY-5). ?at=<character offset> returns only the spans covering that offset, which is how a reviewer jumps from an extracted value to the place it was read.")

   (R "GET" "/api/repo-obj/:id/form-fields" 'repo-form-fields #:perm "files:read" #:scope 'resource
      #:returns (answers 200 "object_id key content_type fields:[object] can_flatten:boolean kinds:[string]")
      #:doc "The AcroForm fields a PDF carries — name, kind, current value and, for a choice field, its options — which is what a caller needs before sending `doc_fill_form` any values (#88 req 2). A document that is not a form answers an empty list, because whether it is one is the question being asked; a box without pdfcpu answers 501, since the question is fine and this instance cannot answer it. `can_flatten` says whether `flatten: true` will work here, flattening being a second binary.")

   ;; ---- annotations: a region a person marked (#65) ------------------------------------
   (R "GET" "/api/repo-obj/:id/annotations" 'annotations-list #:perm "files:read" #:scope 'resource
      #:query (list (opt "version" "string" "`all` for every version of the file; the current one unless given")
                    (opt "review" "string" "Only those a review points to, by its id"))
      #:returns (answers 200 "object_id annotations:[Annotation] kinds:[string] max_body:integer")
      #:doc "The regions people marked on this document, oldest first. Defaults to the CURRENT version, because a region drawn on bytes that have since been replaced does not apply to the ones on screen; `?version=<id>` reads a particular version's and `?version=all` reads every one, each carrying `stale` against the current version. `?review=<id>` narrows to the regions a review decision cited. A document the caller cannot read is a 404, never a 403.")
   (R "POST" "/api/repo-obj/:id/annotations" 'annotations-create #:perm "files:read" #:scope 'resource
      #:body (shape "kind? body?:string|null page?:integer|null bbox?:[number]|null start?:integer|null end?:integer|null version_id?:string|null review_id?:string|null" 'kind "note or highlight; note unless given" 'bbox "Four numbers in the page's own units. Needs `page`" 'start "Where in the text it begins, with `end`")
      #:returns (answers 201 "annotation:Annotation")
      #:doc "Mark a place: `kind` (`note`, which needs a `body`, or `highlight`, which does not), plus a `bbox` of four numbers with its `page`, a `start`/`end` character range into the extracted text, or both. ANYONE WHO MAY READ THE DOCUMENT MAY ANNOTATE IT — a specialist handed a document to review holds the `view` capability, and a review surface they cannot mark up is not one; nothing about the document changes and the row records whose observation it is. Binds to the current version unless `version_id` names another of this document's own; `review_id` links the region to a review decision.")
   (R "GET" "/api/annotations/:id" 'annotation-get #:perm "files:read" #:scope 'resource
      #:returns (answers 200 "annotation:Annotation")
      #:doc "One annotation, authorized on the document it is attached to rather than on its own row.")
   (R "PATCH" "/api/annotations/:id" 'annotation-patch #:perm "files:read" #:scope 'resource #:doc "Change your own annotation's `body`, `page`, `bbox`, `start` or `end`. ONLY THE AUTHOR may: a correction to somebody else's observation is your own annotation, not a rewrite of theirs — the grants table's superseding-record rule and the review queue's terminal decision. Somebody else's is a 403, because the request is fine and the person is wrong for it. Validated as the annotation would be, so a patch cannot reach a state a create could not.")
   (R "DELETE" "/api/annotations/:id" 'annotation-delete #:perm "files:read" #:scope 'resource
      #:returns (answers 200 "ok:boolean")
      #:doc "Remove an annotation. Your own needs nothing beyond having written it; somebody else's needs `files:manage` on the document, which is stewardship of what is attached to it (DSH-2's rule) — and is deliberately a weaker power than editing, which nobody but the author has.")
   (R "GET" "/api/repo-obj/:id/notes" 'repo-notes #:perm "files:read" #:scope 'resource
      #:returns (answers 200 "object_id notes:[Citation]")
      #:doc "The notes that cite this document with a `[[doc:…]]` link, by its id or its key. Only notes the caller may read are listed, and nothing counts the others.")
   (R "GET" "/api/repo-obj/:id/processing" 'repo-processing #:perm "files:read" #:scope 'resource
      #:returns (answers 200 "object_id derived:[object] derived_from:[object] runs:[object] runs_complete:boolean")
      #:doc "\"Processed by\": derived documents, sources, and every run that touched the document.")
   ;; the chain's own two routes sit above nothing that could swallow them, but
   ;; they are kept together so a reader finds the pair
   ;; #66: the external anchor. A receipt is a SIGNED measurement of both hash
   ;; chains, and the series is itself chained so that SUPPRESSION is detectable.
   ;; The reads are `instance:read` (#124) because a receipt carries head hashes
   ;; and counts and no tenant content — a retention credential pulling them is
   ;; how a series gets retained in the first place.
   (R "GET" "/api/admin/anchor" 'anchor-status #:perm "instance:read" #:doc "Anchor status (#66): whether receipt emission is configured, the public key receipts are signed with, the instance's series id, how many receipts exist and the latest sequence and hash. It reports what was EMITTED and deliberately never says anything was RETAINED — the retained copy is the anchor, and the platform cannot verify that somebody else kept it.")
   (R "POST" "/api/admin/anchor/emit" 'anchor-emit #:perm "instance:manage" #:doc "Emit an anchor receipt now: seal the audit chain, read both chains' heads (the review chain per team, the audit chain per org) and sign the measurement with ML-DSA-87 (TMACH_ANCHOR_PQ_KEY). 400 when no anchor key is configured. Two concurrent emissions are refused by the sequence's unique index rather than retried — a forked series could not be told from a forgery.")
   (R "GET" "/api/admin/anchor/receipts" 'anchor-receipts #:perm "instance:read"
      #:query (list (opt "since_seq" "integer" "Only receipts after this number")
                    (opt "limit" "integer" "How many to answer, 100 unless given and at most 1000"))
      #:doc "Anchor receipts, newest first, or oldest-first from `?since_seq=`. Each carries the exact signed payload bytes, its signature, the public key that signed it, its sequence and its predecessor's hash. `limit` caps at 1000.")
   (R "GET" "/api/admin/anchor/export" 'anchor-export #:perm "instance:read"
      #:query (list (opt "since_seq" "integer" "Only receipts after this number")
                    (opt "limit" "integer" "How many to answer, 10000 unless given and at most 100000"))
      #:doc "Anchor receipts as JSONL, oldest first, for retention OUTSIDE this instance's trust domain. `?since_seq=` asks for only what a retainer does not yet hold, so the file appends. Verify a retained copy offline with `racket cli/telemachus-anchor.rkt verify <file> --public-key <hex>` — which needs neither this server nor its database, because an anchor is worth something precisely when the instance is the suspect.")
   (R "GET" "/api/admin/audit/verify" 'audit-verify #:perm "instance:read"
      #:query (list (opt "org" "string" "One company, by id"))
      #:doc "Verify the audit log's hash chain for one org, naming the first broken entry.")
   (R "GET" "/api/admin/audit/export" 'audit-export #:perm "instance:manage"
      #:query (list (opt "org" "string" "One company, by id"))
      #:doc "Export one org's audit log as JSONL over a date range, chain fields included.")
   (R "GET" "/api/repo-obj/:id/reads" 'repo-reads #:perm "files:read" #:scope 'resource
      #:query (list (opt "limit" "integer" "How many to answer, 100 unless given and at most 500")
                    (opt "offset" "integer" "How many to skip"))
      #:returns (answers 200 "object_id reads:[object]")
      #:doc "Who read this document, when and from where: reads, presign issuance and redemption, including refused attempts.")
   (R "GET" "/api/share-targets" 'share-targets #:perm "files:read"
      #:returns (answers 200 "users:[object] teams:[object]")
      #:doc "Who a document can be shared with: the team's people and the org's teams.")
   (R "POST" "/api/repo-obj/:id/visibility" 'repo-visibility #:perm "files:manage" #:scope 'resource
      #:body (shape "visibility" 'visibility "private, team or shared")
      #:returns (answers 200 "File")
      #:doc "Set private, team or shared.")
   (R "GET" "/api/repo-obj/:id/content" 'repo-get #:perm "files:read" #:scope 'resource
      #:query (list (opt "version" "string" "An earlier version's id, from `GET /api/repo-obj/:id`; the current one unless given")
                    (opt "disposition" "string" "`inline` to show it in a browser, when its type is safe to show"))
      #:doc "Download the bytes (?version= for history). Attachment + nosniff unless the type is on the inline allowlist.")
   (R "POST" "/api/repo-obj/:id/presign" 'repo-presign #:perm "files:read" #:scope 'resource
      #:query (list (opt "expires" "integer" "Seconds the link works for, 900 unless given and at most 604800"))
      #:returns (answers 200 "url expires_in:integer key")
      #:doc "A time-boxed presigned S3 URL, signed with the caller's own newest S3 key.")
   ;; Above the bare /api/repo-obj/:id — first match wins in list order.
   (R "GET" "/api/repo-obj/:id/traces" 'repo-traces #:perm "files:read" #:scope 'resource
      #:returns (answers 200 "id key deleted:boolean versions:integer blobs:integer text:integer grants:integer derived:integer derivation_rows:integer job_payloads:integer audit:integer")
      #:doc "What is LEFT of an object: versions, extracted text, derived documents, derivation rows, grants, blobs still present, and jobs whose payload or result still quotes its id. The verification read for a deletion request (#86) — \"I called DELETE and got a 200\" is not evidence, and this is. `audit` is reported and is NOT a trace to drive to zero: the audit log is deliberately what survives an erasure.")
   (R "GET" "/api/repo-obj/:id" 'repo-meta #:perm "files:read" #:scope 'resource
      #:returns (answers 200 "File")
      #:doc "Object metadata with its versions.")
   (R "DELETE" "/api/repo-obj/:id" 'repo-delete #:perm "files:delete" #:scope 'resource
      #:query (list (opt "cascade" "boolean" "1 also deletes what was made from it")
                    (opt "detach" "boolean" "With `cascade`, keeps those files and forgets where they came from")
                    (opt "dry_run" "boolean" "1 says what would be deleted and deletes nothing"))
      #:returns (answers 200 "ok:boolean id? deleted?:[string] detached?:[string] freed?:integer dry_run?:boolean")
      #:doc "Delete an object. Bytes are released when nothing in the ORG still references them — another version, another object, or an IN-FLIGHT upload's staged part. `?cascade=1` also deletes everything derived from it, transitively (the extracted JSON, the filled form, each translation), as ONE audited act; `?detach=1` with it keeps those objects and removes the derivation rows instead, so nothing is left saying it came from something that is gone. `?dry_run=1` reports what would go and changes nothing. A cascade is ALL-OR-NOTHING on permission: an object in the tree you may not delete refuses the whole operation by name, because a half-cascaded tree cannot be told apart from a finished one.")
   ;; #192 slice 2: streamed capture. Three routes over the staging tables the S3
   ;; listener has used since slice 52 — numbered parts, assembled at Complete by
   ;; the same `repo-put!` a single-shot PUT uses, so a finished upload versions,
   ;; bills, audits and FIRES A TRIGGER exactly as that one does. Deliberately NOT
   ;; named for voice notes: the chunking has nothing to do with audio (STG-3).
   (R "POST" "/api/uploads" 'staged-begin #:perm "files:write"
      #:body (shape "key content_type? visibility?:string|null" 'visibility "private, team or shared")
      #:returns (answers 201 "Upload")
      #:doc "Begin an upload that will arrive in parts — for anything being recorded or produced WHILE it is uploaded, which is what makes a long voice note possible without one 40 MB body. Takes `key`, optional `content_type` and `visibility`. The key is validated here rather than at completion, so a client is refused before sending the recording rather than after. Answers an `upload_id`, the part ceiling and the per-part byte ceiling.")
   (R "GET" "/api/uploads/:id" 'staged-get #:perm "files:write"
      #:returns (answers 200 "Upload")
      #:doc "What has landed so far: the part numbers and their sizes. This is the resume read — the parts it lists are the ones a client does NOT have to send again.")
   (R "PUT" "/api/uploads/:id/parts/:n" 'staged-part #:perm "files:write"
      #:raw "application/octet-stream"
      #:returns (answers 200 "upload_id part:integer size:integer digest")
      #:doc "One chunk, as the raw request body, at part number `n` (1 or above). A retry of the same number REPLACES it, which is the point of numbering them: a chunk whose request failed costs that chunk rather than the whole recording. Each part is staged as its own content-addressed blob and charged against storage.bytes on arrival, so an upload that is never completed is visible in usage rather than free; aborting or reaping refunds it. `TMACH_MAX_UPLOAD` caps one part.")
   (R "POST" "/api/uploads/:id/complete" 'staged-complete #:perm "files:write" #:doc "Assemble the parts in ASCENDING order into a repository object and finish the upload. The client does not name the order — a streamed capture has one writer and ascending IS the order, where the S3 surface must take a list because its parts arrive concurrently. Written through the ordinary `repo-put!`, so the object is versioned, quota-checked, audited and evaluated by triggers.")
   (R "DELETE" "/api/uploads/:id" 'staged-abort #:perm "files:write"
      #:returns (answers 200 "aborted")
      #:doc "Give up on an upload and refund its staged bytes. An upload nobody finishes is reaped on its newest part's clock (TMACH_UPLOAD_REAP_HOURS), so this is the polite version rather than the only one.")
   (R "PUT" "/api/repo/*key" 'repo-put #:perm "files:write" #:scope 'resource
      #:query (list (opt "filename" "string" "The name to show and to download as")
                    (opt "visibility" "string" "private, team or shared"))
      #:raw "application/octet-stream"
      #:returns (answers 201 "File")
      #:doc "Upload a raw body to a key (?filename=, ?visibility=); writing an existing key adds a version. Triggers evaluate here.")
   (R "GET" "/api/s3/credentials" 's3-creds #:doc "The caller's S3 access keys (secrets never shown again) and the endpoint/bucket to use them with.")
   (R "POST" "/api/s3/credentials" 's3-cred-create #:doc "Issue an S3 access key, optionally scoped (add workflows:run for a prefix that should fire triggers).")
   (R "DELETE" "/api/s3/credentials/:id" 's3-cred-revoke #:doc "Revoke an S3 access key; presigned links signed with it die with it.")

   ;; ---- workflows, triggers, runs ------------------------------------------------------
   (R "POST" "/api/workflows" 'workflows-create #:perm "workflows:write" #:feature "workflows"
      #:returns (answers 201 "id slug name version:integer status source spec:object")
      #:doc "Publish a workflow spec (validated; unknown fields refused); re-publishing a slug bumps its version.")
   (R "GET" "/api/workflows" 'workflows-list #:perm "workflows:read" #:feature "workflows"
      #:returns (answers 200 "workflows:[Workflow]")
      #:doc "The team's workflow definitions, plugin-contributed ones materialized on first look.")
   (R "GET" "/api/workflows/schema" 'workflow-schema #:auth 'public #:doc "The workflow spec format: version, step kinds, binding references, predicates.")
   (R "POST" "/api/workflows/:slug/run" 'workflow-run #:perm "workflows:run" #:feature "workflows"
      #:body (shape "input?:object dedupe?:boolean idempotency_key?" 'input "What the workflow asks for. `GET /api/workflows/:slug` lists it under `spec.input`, and all of it is required" 'dedupe "true answers the earlier run when the same input was already run" 'idempotency_key "Sent again with the same key, the request answers the first result and starts nothing. The `Idempotency-Key` header does the same")
      #:returns (answers 202 "Run")
      #:doc "Start a run with {input}; declared inputs are required and typed. Returns 202 with the run.")
   (R "GET" "/api/doc-triggers" 'doc-triggers-list #:perm "workflows:read" #:feature "workflows"
      #:returns (answers 200 "triggers:[Trigger] budget:object")
      #:doc "The team's upload triggers, with the team's remaining AI budget.")
   (R "POST" "/api/doc-triggers" 'doc-triggers-create #:perm "workflows:write" #:feature "workflows"
      #:body (shape "workflow_slug match_prefix?:string|null match_types?:string|[string]|null match_attrs?:object|null input?:object|null enabled?:boolean|null fire_on_derived?:boolean|null" 'match_prefix "Only files whose key starts with this" 'match_types "Content types, as a list or separated by commas" 'match_attrs "Only files with these field values" 'input "What to give the workflow besides the file" 'fire_on_derived "Also run on files another workflow made")
      #:returns (answers 201 "Trigger")
      #:doc "Create a trigger: workflow_slug, match_prefix, match_types, match_attrs, input, fire_on_derived. `match_attrs` is an object of object-metadata key to value, all of which must match (equality only, the `?attr=` vocabulary) — a trigger that names attributes also fires when a document's metadata CHANGES, which is how a type recorded by doc_classify starts a pipeline.")
   (R "GET" "/api/doc-triggers/:id" 'doc-trigger-get #:perm "workflows:read" #:scope 'resource
      #:returns (answers 200 "id workflow_slug enabled:boolean fires:[object]")
      #:doc "One trigger with its fire history (which version, which run, or why not).")
   (R "PATCH" "/api/doc-triggers/:id" 'doc-trigger-update #:perm "workflows:write" #:scope 'resource
      #:body (shape "workflow_slug? match_prefix?:string|null match_types?:string|[string]|null match_attrs?:object|null input?:object|null enabled?:boolean|null fire_on_derived?:boolean|null" 'match_prefix "Only files whose key starts with this" 'match_types "Content types, as a list or separated by commas" 'match_attrs "Only files with these field values" 'input "What to give the workflow besides the file" 'fire_on_derived "Also run on files another workflow made")
      #:returns (answers 200 "Trigger")
      #:doc "Change a trigger's fields; absent fields are left alone.")
   (R "DELETE" "/api/doc-triggers/:id" 'doc-trigger-delete #:perm "workflows:write" #:scope 'resource
      #:returns (answers 200 "ok:boolean")
      #:doc "Delete a trigger and its history; the runs it started remain.")
   (R "GET" "/api/workflows/:slug" 'workflow-get #:perm "workflows:read" #:scope 'resource #:feature "workflows"
      #:returns (answers 200 "id slug name version:integer status source spec:object")
      #:doc "One workflow definition with its spec.")
   (R "GET" "/api/runs" 'runs-list #:perm "workflows:read" #:feature "workflows"
      #:returns (answers 200 "runs:[object]")
      #:doc "The team's runs, newest first.")
   (R "POST" "/api/runs/:id/cancel" 'run-cancel #:perm "workflows:run" #:feature "workflows" #:doc "Cancel a run; a step already executing finishes, the next never starts.")
   (R "GET" "/api/runs/:id" 'run-get #:perm "workflows:read" #:scope 'resource #:feature "workflows"
      #:returns (answers 200 "Run")
      #:doc "One run with its steps, inputs, outputs and errors.")
   (R "GET" "/api/reviews" 'reviews-list #:perm "reviews:read"
      #:query (list (opt "status" "string" "pending unless given; decided, canceled or all"))
      #:returns (answers 200 "reviews:[Review] pending:integer")
      #:doc "The team's review queue, newest first. ?status=pending (the default), decided, canceled or all.")
   ;; literal paths BEFORE the :id pattern — first match wins in list order, and
   ;; /api/reviews/:id would otherwise swallow both of these
   (R "GET" "/api/reviews/stats" 'review-stats #:perm "reviews:read"
      #:query (list (opt "since" "integer" "Seconds since 1970; everything unless given"))
      #:returns (answers 200 "stats:[object] since:integer")
      #:doc "How often the team let the AI's output stand: approve / revise / reject per workflow and step, with the mean time to a decision. A query over decisions already made, not a separate evaluation system. ?since=<epoch ms> narrows the window.")
   (R "GET" "/api/reviews/verify" 'review-verify #:perm "audit:read" #:doc "Walk the team's decision chain and recompute it, naming the first decision whose stored hash does not match its contents. Detects a record altered in place or removed; does NOT detect a rewrite by someone who can write the table, which would need an external anchor.")
   (R "GET" "/api/reviews/:id" 'review-get #:perm "reviews:read"
      #:returns (answers 200 "Review")
      #:doc "One review: what is under review, the checklist to answer, and the decision if it has been made.")
   (R "POST" "/api/reviews/:id/decide" 'review-decide #:perm "reviews:decide"
      #:body (shape "verdict rationale?:string|null answers?:object|null" 'verdict "approve, revise or reject" 'rationale "Required to revise or reject" 'answers "The checklist, by key")
      #:returns (answers 200 "Review")
      #:doc "Decide a review: {verdict: approve|revise|reject, rationale, answers}. A rationale is required for revise and reject; a four-eyes review refuses the author. The run it parked resumes down the branch the verdict names.")

   ;; ---- knowledge graph ---------------------------------------------------------------
   (R "GET" "/api/kg/entities" 'kg-entities #:perm "files:read"
      #:query (list (opt "q" "string" "Part of a name; everything unless given")
                    (opt "type" "string" "One of the answer's `types`"))
      #:returns (answers 200 "entities:[Entity] types:[string] stats:object")
      #:doc "Find entities by ?q= and ?type=; only those with a mention the caller can read.")
   (R "GET" "/api/kg/guidance" 'kg-guidance-get #:perm "files:read" #:doc "The team's guidance to the knowledge-graph extractor, `{text, max}`: its own words about which entities and predicates matter in its documents, appended to the extraction prompt. Empty when the team has none.")
   (R "PUT" "/api/kg/guidance" 'kg-guidance-put #:perm "settings:manage"
      #:body (shape "text")
      #:returns (answers 200 "text max:integer")
      #:doc "Set the team's guidance to the knowledge-graph extractor from `{text}`, at most `max` characters; an empty text clears it. It steers what the model looks for and cannot change what the extractor accepts. Documents already extracted are not re-read.")
   (R "GET" "/api/kg/overview" 'kg-overview #:perm "files:read" #:doc "The best-connected part of the team's graph as nodes and edges, for a picture with no entity chosen: entities ranked by how many relations they take part in, each walked out to its connected piece, stopping at `cap` nodes and reporting `truncated` when it did. A node or an edge appears only under the mention rule.")
   (R "GET" "/api/kg/entities/:id/graph" 'kg-graph #:perm "files:read" #:scope 'resource
      #:query (list (opt "hops" "integer" "1 or 2; 1 unless given"))
      #:doc "An entity's neighbourhood as nodes and edges, for a drawing: `?hops=` 1 or 2, clamped. The walk takes neighbours in name order and stops at `cap` nodes, reporting `truncated` when it did, so the same graph gives the same picture on every instance. A node or an edge appears only under the mention rule — a fact the caller has no readable mention of is not drawn. An entity the caller cannot see and one that does not exist are the same 404.")
   (R "GET" "/api/kg/entities/:id" 'kg-entity #:perm "files:read" #:scope 'resource
      #:returns (answers 200 "id name type description:string|null mentions:[object] relations:[object]")
      #:doc "One entity with its relations and mentions, each mention filtered by the source document's visibility.")
   (R "POST" "/api/kg/extract" 'kg-extract #:perm "workflows:run" #:feature "workflows"
      #:returns (answers 202 "Run")
      #:doc "Queue the index-knowledge workflow over the team's unextracted documents.")

   ;; ---- administration ----------------------------------------------------------------
   (R "POST" "/api/admin/seed" 'admin-seed #:perm "settings:manage" #:doc "Seed sample notes and documents into the caller's team.")
   (R "GET" "/api/metrics" 'metrics #:perm "instance:read" #:doc "Operational metrics.")
   (R "GET" "/api/features" 'features
      #:returns (answers 200 "features:[Feature]")
      #:doc "The team's feature flags.")
   (R "POST" "/api/features/:name" 'feature-toggle #:perm "settings:manage"
      #:body (shape "enabled?:boolean")
      #:returns (answers 200 "ok:boolean feature enabled:boolean effective:boolean")
      #:doc "Enable or disable a feature for the team; a team may tighten what a layer above allows, never loosen it.")
   (R "GET" "/api/instance-features" 'instance-features #:perm "instance:manage" #:doc "Which features the instance allows at all; absence means allowed.")
   (R "PUT" "/api/instance-features" 'instance-features-put #:perm "instance:manage" #:doc "Turn a feature off for the whole instance; no org or team can turn it back on.")
   (R "GET" "/api/org/features" 'org-features #:perm "org:read" #:feature #f #:doc "Which features the caller's own company allows.")
   (R "PUT" "/api/org/features" 'org-features-put #:perm "org:manage" #:doc "Turn a feature off for the caller's own company; its teams cannot turn it back on.")
   (R "GET" "/api/plugins" 'plugins
      #:returns (answers 200 "plugins:[object] sandboxed:[object] failed:[object]")
      #:doc "The loaded plugins with their tools and workflows.")
   (R "GET" "/api/mcp" 'mcp
      #:returns (answers 200 "servers:[McpServer] room?:Room can_manage?:boolean tokens_sealed?:boolean")
      #:doc "The configured MCP servers with their status and the tools that are on. With `instance:read`, also every tool each one offers, what it costs the model's context, and why a server failed.")
   (R "POST" "/api/mcp" 'mcp-create #:perm "instance:manage" #:body (body-object (hasheq 'name (of "string") 'url (of "string") 'token (of "string" "null") 'timeout (of "integer" "null") 'enabled (of "boolean")) #:required '("name" "url"))
      #:returns (answers 201 "server:McpServer room:Room")
      #:doc "Add an MCP server reached by URL and connect to it now. The token is stored sealed and never returned. A local program cannot be added here, only in the config file. Its tools start off.")
   (R "POST" "/api/mcp/test" 'mcp-test #:perm "instance:manage" #:body (body-object (hasheq 'url (of "string") 'token (of "string" "null")) #:required '("url"))
      #:returns (answers 200 "ok:boolean error? tools?:[object]")
      #:doc "Try an MCP server's address and token without saving them. `ok` says whether it connected, with the tools it offers or the reason it failed.")
   (R "PATCH" "/api/mcp/:server" 'mcp-update #:perm "instance:manage" #:body (body-object (hasheq 'url (of "string") 'token (of "string" "null") 'timeout (of "integer" "null") 'enabled (of "boolean")))
      #:returns (answers 200 "server:McpServer room:Room")
      #:doc "Change an MCP server that was added here, and connect again. A token left out is kept, and null removes it; a new address on another host needs the token again.")
   (R "DELETE" "/api/mcp/:server" 'mcp-delete #:perm "instance:manage"
      #:returns (answers 200 "ok:boolean removed")
      #:doc "Remove an MCP server that was added here. Its tools are gone at once.")
   (R "POST" "/api/mcp/:server/reconnect" 'mcp-reconnect #:perm "instance:manage"
      #:returns (answers 200 "server:McpServer room:Room")
      #:doc "Connect to an MCP server again and read its tool list, for a server from the config file too. No restart is needed for one that was not available at start.")
   (R "PUT" "/api/mcp/:server/tools" 'mcp-tools-put #:perm "instance:manage" #:body (body-object (hasheq 'tools (hash-set (of "array" "string") 'items (of "string"))) #:required '("tools"))
      #:returns (answers 200 "server:McpServer room:Room")
      #:doc "Choose which of an MCP server's tools are on for the whole instance: a list of its tool names, or \"all\". It applies at once and wins over the config file.")
   (R "DELETE" "/api/mcp/:server/tools" 'mcp-tools-delete #:perm "instance:manage"
      #:returns (answers 200 "server:McpServer room:Room")
      #:doc "Forget the choice made here. The server's entry in the config file decides again, and with nothing there its tools are off.")
   (R "GET" "/api/oop" 'oop #:doc "Connected sandboxed (out-of-process) plugins and the capabilities they may ask for.")
   (R "POST" "/api/tools/:name" 'tool-toggle #:perm "settings:manage"
      #:body (shape "enabled?:boolean" 'enabled "true unless given")
      #:returns (answers 200 "ok:boolean tool enabled:boolean")
      #:doc "Enable or disable a tool for the team.")))

;; ---- matching --------------------------------------------------------------------------
(define (pattern-segments path)
  (filter (lambda (s) (not (string=? s ""))) (string-split path "/" #:trim? #f)))

;; the names bound by a pattern, in order — the handler receives them positionally
(define (route-params r)
  (for/list ([seg (in-list (pattern-segments (rt-path r)))]
             #:when (or (string-prefix? seg ":") (string-prefix? seg "*")))
    (substring seg 1)))

;; -> (values entry param-values) or (values #f #f)
(define (match-route method segs) (match-routes ROUTES method segs))
(define (match-routes routes method segs)
  (define ss (filter (lambda (s) (not (string=? s ""))) segs))
  (let loop ([rs routes])
    (cond
      [(null? rs) (values #f #f)]
      [(not (string=? (rt-method (car rs)) method)) (loop (cdr rs))]
      [else
       (define m (match-pattern (pattern-segments (rt-path (car rs))) ss))
       (if m (values (car rs) m) (loop (cdr rs)))])))

;; -> a list of bound values, or #f
(define (match-pattern pat segs)
  (let loop ([pat pat] [segs segs] [acc '()])
    (cond
      [(null? pat) (and (null? segs) (reverse acc))]
      [(string-prefix? (car pat) "*")
       ;; the rest of the path — possibly EMPTY: /beta/bundle/<plugin>/ (a trailing
       ;; slash, meaning the bundle's index.html) has no rest segment, and the beta
       ;; tour lands exactly there. Requiring one 404ed every Tier-B bundle root.
       (reverse (cons (string-join segs "/") acc))]
      [(null? segs) #f]
      [(string-prefix? (car pat) ":") (loop (cdr pat) (cdr segs) (cons (car segs) acc))]
      [(string=? (car pat) (car segs)) (loop (cdr pat) (cdr segs) acc)]
      [else #f])))
