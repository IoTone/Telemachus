#lang racket/base

;; domain/db/migrations.rkt — the app schema, as ordered db-kit migrations.
;; sqlite dialect today (booleans as INTEGER 0/1, timestamps as TEXT with a
;; CURRENT_TIMESTAMP default, JSON as TEXT). A Postgres backend would branch the
;; `up` steps by dialect; the runner is already dialect-agnostic.

(require db-kit/portable db-kit/migrate racket/string
         "id.rkt"
         "../repo/blobs.rkt")   ; 0022 moves document bodies into the blob store

(provide all-migrations)

(define (exec* conn . stmts)
  (for ([s (in-list stmts)]) (query-exec conn s)))

;; 0001 — RBAC & core (slice 1): users, teams, memberships, roles,
;; role_permissions, api_tokens, resource_grants, audit_log.
(define m-0001-core
  (migration "0001-core"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE users ("
        "  id TEXT PRIMARY KEY,"
        "  username TEXT NOT NULL UNIQUE,"
        "  display_name TEXT,"
        "  email TEXT,"
        "  password_hash TEXT,"
        "  totp_secret TEXT,"
        "  is_operator INTEGER NOT NULL DEFAULT 0,"
        "  status TEXT NOT NULL DEFAULT 'active',"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")

       (string-append
        "CREATE TABLE teams ("
        "  id TEXT PRIMARY KEY,"
        "  slug TEXT NOT NULL UNIQUE,"
        "  name TEXT NOT NULL,"
        "  status TEXT NOT NULL DEFAULT 'active',"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")

       (string-append
        "CREATE TABLE memberships ("
        "  id TEXT PRIMARY KEY,"
        "  user_id TEXT NOT NULL,"
        "  team_id TEXT NOT NULL,"
        "  role_key TEXT NOT NULL,"
        "  status TEXT NOT NULL DEFAULT 'active',"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  UNIQUE(user_id, team_id))")
       "CREATE INDEX idx_memberships_user ON memberships(user_id)"
       "CREATE INDEX idx_memberships_team ON memberships(team_id)"

       (string-append
        "CREATE TABLE roles ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT,"                          ; NULL = built-in / global
        "  key TEXT NOT NULL,"
        "  name TEXT NOT NULL,"
        "  is_builtin INTEGER NOT NULL DEFAULT 0,"
        "  UNIQUE(team_id, key))")

       (string-append
        "CREATE TABLE role_permissions ("
        "  role_id TEXT NOT NULL,"
        "  permission TEXT NOT NULL,"
        "  UNIQUE(role_id, permission))")
       "CREATE INDEX idx_role_perms_role ON role_permissions(role_id)"

       (string-append
        "CREATE TABLE api_tokens ("
        "  id TEXT PRIMARY KEY,"
        "  user_id TEXT NOT NULL,"
        "  team_id TEXT NOT NULL,"
        "  name TEXT,"
        "  token_hash TEXT NOT NULL,"
        "  prefix TEXT NOT NULL,"
        "  scopes TEXT NOT NULL DEFAULT '[]',"     ; JSON array of permission strings
        "  status TEXT NOT NULL DEFAULT 'active',"
        "  expires_at TEXT,"
        "  last_used_at TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_tokens_hash ON api_tokens(token_hash)"

       (string-append
        "CREATE TABLE resource_grants ("
        "  id TEXT PRIMARY KEY,"
        "  resource_type TEXT NOT NULL,"
        "  resource_id TEXT NOT NULL,"
        "  principal_type TEXT NOT NULL,"          ; user | team
        "  principal_id TEXT NOT NULL,"
        "  permission TEXT NOT NULL,"
        "  granted_by TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  UNIQUE(resource_type, resource_id, principal_type, principal_id, permission))")
       "CREATE INDEX idx_grants_res ON resource_grants(resource_type, resource_id)"

       (string-append
        "CREATE TABLE audit_log ("
        "  id TEXT PRIMARY KEY,"
        "  actor_type TEXT,"
        "  actor_id TEXT,"
        "  team_id TEXT,"
        "  action TEXT NOT NULL,"
        "  resource_type TEXT,"
        "  resource_id TEXT,"
        "  result TEXT,"
        "  at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  meta TEXT)")
       "CREATE INDEX idx_audit_team ON audit_log(team_id)"))))

;; 0002 — notes: a first ownable/shareable resource (slice 5). Carries the
;; through-line every app resource has: team_id + owner_user_id + visibility.
(define m-0002-notes
  (migration "0002-notes"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE notes ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  owner_user_id TEXT NOT NULL,"
        "  visibility TEXT NOT NULL DEFAULT 'team',"   ; team | private | shared
        "  title TEXT NOT NULL DEFAULT '',"
        "  body TEXT NOT NULL DEFAULT '',"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_notes_team ON notes(team_id)"
       "CREATE INDEX idx_notes_owner ON notes(owner_user_id)"))))

;; 0003 — quotas & usage metering (slice 6). Per-subject limits + an append-only
;; usage ledger; concurrency limits are read by the governor.
(define m-0003-quota
  (migration "0003-quota"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE quota_limits ("
        "  id TEXT PRIMARY KEY,"
        "  subject_type TEXT NOT NULL,"                ; team | user
        "  subject_id TEXT NOT NULL,"
        "  dimension TEXT NOT NULL,"                   ; ai.tokens.total | ai.requests | ai.concurrency
        "  limit_value INTEGER NOT NULL,"
        "  \"window\" TEXT NOT NULL DEFAULT 'day',"     ; day | minute | instant ("window" is reserved in PG)
        "  UNIQUE(subject_type, subject_id, dimension))")
       (string-append
        "CREATE TABLE usage_ledger ("
        "  id TEXT PRIMARY KEY,"
        "  subject_type TEXT NOT NULL,"
        "  subject_id TEXT NOT NULL,"
        "  dimension TEXT NOT NULL,"
        "  amount INTEGER NOT NULL,"
        "  at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_usage_subj ON usage_ledger(subject_type, subject_id, dimension)"))))

;; 0004 — per-team tool activation (plugin SDK: every tool can be turned off).
;; Absence of a row = enabled (default on).
(define m-0004-tools
  (migration "0004-tools"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE tool_settings ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  tool_name TEXT NOT NULL,"
        "  enabled INTEGER NOT NULL DEFAULT 1,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  UNIQUE(team_id, tool_name))")))))

;; 0005 — translation app (slice 17): a team-scoped translation history and a
;; team glossary (consistent terminology per target language). Same through-line:
;; team_id + owner_user_id. The app meters AI spend through the usual quotas.
(define m-0005-translate
  (migration "0005-translate"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE translations ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  owner_user_id TEXT NOT NULL,"
        "  source_lang TEXT NOT NULL DEFAULT 'auto',"
        "  target_lang TEXT NOT NULL,"
        "  source_text TEXT NOT NULL,"
        "  result_text TEXT NOT NULL DEFAULT '',"
        "  model TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_translations_team ON translations(team_id)"
       (string-append
        "CREATE TABLE glossary ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  target_lang TEXT NOT NULL,"
        "  term TEXT NOT NULL,"
        "  translation TEXT NOT NULL,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  UNIQUE(team_id, target_lang, term))")
       "CREATE INDEX idx_glossary_team ON glossary(team_id, target_lang)"))))

;; 0006 — hosted onboarding (slice 19): idempotent tenant provisioning + one-time
;; activation tokens. users.status ('invited' | 'active' | 'suspended') already
;; exists as TEXT; no column change needed. See docs/design/saas-onboarding.md.
(define m-0006-saas
  (migration "0006-saas"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE provisioning ("
        "  id TEXT PRIMARY KEY,"
        "  provision_id TEXT NOT NULL UNIQUE,"          ; external id (subscription/vm/signup)
        "  source TEXT NOT NULL,"                       ; signup | subscription | vm
        "  plan TEXT NOT NULL DEFAULT 'trial',"
        "  status TEXT NOT NULL DEFAULT 'seeded',"      ; seeded | activated | suspended | deprovisioned
        "  owner_user_id TEXT,"
        "  team_id TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       (string-append
        "CREATE TABLE activation_tokens ("
        "  id TEXT PRIMARY KEY,"
        "  user_id TEXT NOT NULL,"
        "  token_hash TEXT NOT NULL,"
        "  prefix TEXT NOT NULL,"
        "  expires_at TEXT,"
        "  used_at TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_activation_hash ON activation_tokens(token_hash)"))))

;; 0007 — per-team feature activation (slice 24). Absence of a row = enabled
;; (default on), mirroring tool_settings. Lets a team turn whole features off.
(define m-0007-features
  (migration "0007-features"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE feature_settings ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  feature TEXT NOT NULL,"
        "  enabled INTEGER NOT NULL DEFAULT 1,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  UNIQUE(team_id, feature))")))))

;; 0008 — documents (slice 26): the ownable resource behind the research /
;; document-translation apps. Same through-line as notes (team_id + owner_user_id
;; + visibility), with a larger `content` body; listing is offset-paginated.
(define m-0008-documents
  (migration "0008-documents"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE documents ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  owner_user_id TEXT NOT NULL,"
        "  visibility TEXT NOT NULL DEFAULT 'team',"
        "  title TEXT NOT NULL DEFAULT '',"
        "  content TEXT NOT NULL DEFAULT '',"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_documents_team ON documents(team_id)"))))

;; 0009 — AI workload jobs (slice 27): the async scheduler's queue. Work is
;; claimed atomically and run by a bounded worker pool. See
;; docs/design/ai-queue-and-concurrency.md.
(define m-0009-jobs
  (migration "0009-jobs"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE jobs ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  user_id TEXT NOT NULL,"
        "  kind TEXT NOT NULL,"
        "  status TEXT NOT NULL DEFAULT 'queued',"     ; queued|running|canceling|done|error|canceled
        "  priority INTEGER NOT NULL DEFAULT 0,"
        "  payload TEXT NOT NULL DEFAULT '{}',"
        "  result TEXT,"
        "  error TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  started_at TEXT,"
        "  finished_at TEXT)")
       "CREATE INDEX idx_jobs_team ON jobs(team_id)"
       "CREATE INDEX idx_jobs_status ON jobs(status)"))))

;; 0010 — beta onboarding (slice 33): pre-sales prospect capture for qualifying beta
;; customers. NOT users/accounts — just leads an internal team reviews, each vetted
;; by an LLM judge. Public signup writes here; owners review. See docs/design.
(define m-0010-prospects
  (migration "0010-prospects"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE prospects ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"                       ; the internal team that owns the pipeline
        "  name TEXT NOT NULL DEFAULT '',"
        "  email TEXT NOT NULL DEFAULT '',"
        "  company TEXT NOT NULL DEFAULT '',"
        "  job_title TEXT NOT NULL DEFAULT '',"
        "  revenue TEXT NOT NULL DEFAULT '',"            ; self-reported range
        "  use_case TEXT NOT NULL DEFAULT '',"
        "  source TEXT NOT NULL DEFAULT 'beta',"
        "  status TEXT NOT NULL DEFAULT 'new',"          ; new|verifying|reviewed|qualified|rejected
        "  judge TEXT,"                                  ; JSON verdict from the LLM judge
        "  decided_by TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_prospects_team ON prospects(team_id)"))))

;; 0011 — anti-abuse hardening (slice 36): a portable epoch column for velocity
;; windows (dialect-neutral, numeric) + a signals blob the LLM judge weighs.
(define m-0011-prospect-signals
  (migration "0011-prospect-signals"
    (lambda (conn)
      (exec* conn
       "ALTER TABLE prospects ADD COLUMN created_epoch INTEGER NOT NULL DEFAULT 0"
       "ALTER TABLE prospects ADD COLUMN signals TEXT"))))

;; 0012 — company qualifying details (slice 38): more B2B signal for the LLM judge
;; to weigh — a company address and phone (both optional). company is now optional
;; too (individuals can still apply); the fields' required flags live in the
;; onboarding provider, not the schema.
(define m-0012-prospect-company
  (migration "0012-prospect-company"
    (lambda (conn)
      (exec* conn
       "ALTER TABLE prospects ADD COLUMN company_address TEXT NOT NULL DEFAULT ''"
       "ALTER TABLE prospects ADD COLUMN phone TEXT NOT NULL DEFAULT ''"))))

;; 0013 — extensible prospect model (slice 39): custom, program-specific fields land
;; in a generic JSON blob keyed by field key, so new fields need no per-deployment
;; migration. Typed columns remain only for what core logic queries (email/velocity,
;; name, status, judge, signals). See docs/design/beta-onboarding-experience.md §1.
(define m-0013-prospect-attributes
  (migration "0013-prospect-attributes"
    (lambda (conn)
      (exec* conn
       "ALTER TABLE prospects ADD COLUMN attributes TEXT"))))

;; 0014 — onboarding experiences (slice 40): the beta landing experience becomes
;; admin-editable data with a draft/publish workflow, per (team, key). Source of
;; truth moves from code/env to storage; ENV still seeds first-boot defaults via a
;; base experience when nothing is published. See docs/design/beta-onboarding-experience.md §2.
(define m-0014-onboarding-experiences
  (migration "0014-onboarding-experiences"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE onboarding_experiences ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  key TEXT NOT NULL DEFAULT 'beta',"
        "  status TEXT NOT NULL DEFAULT 'draft',"     ; draft | published
        "  config TEXT NOT NULL,"                     ; full experience JSON (judge_system included)
        "  updated_by TEXT,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_onboarding_exp ON onboarding_experiences(team_id, key, status)"))))

;; 0015 — onboarding assets (slice 42): locally-hosted brand assets (logo, hero
;; image, custom font) for the skinnable landing. Stored base64 in a dialect-neutral
;; TEXT column and served from our own origin — no external URLs (privacy: a public
;; beta page must not leak a prospect's IP to a CDN). See docs/design/beta-onboarding-experience.md §4.
(define m-0015-onboarding-assets
  (migration "0015-onboarding-assets"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE onboarding_assets ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  kind TEXT NOT NULL DEFAULT 'image',"      ; image | font
        "  mime TEXT NOT NULL,"
        "  filename TEXT NOT NULL DEFAULT '',"
        "  size INTEGER NOT NULL DEFAULT 0,"          ; decoded byte length
        "  data TEXT NOT NULL,"                       ; base64-encoded bytes
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_onboarding_assets_team ON onboarding_assets(team_id)"))))

;; 0016 — organizations (slice 45): the tenancy layer ABOVE teams, so one instance
;; can serve several companies. Supersedes decision TEN (single implicit org).
;; See docs/design/multi-tenancy.md.
;;
;; The org row always exists — even single-tenant, where it is the one implicit
;; org. Same schema, same authorization path in both modes; the feature flag
;; switches surface area, not semantics.
;;
;; `teams.slug` must become per-org unique (two companies may both want an
;; "engineering" team). SQLite cannot drop an inline UNIQUE, so this branches on
;; dialect: rebuild-and-copy on SQLite, DROP/ADD CONSTRAINT on PostgreSQL.
(define m-0016-orgs
  (migration "0016-orgs"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE orgs ("
        "  id TEXT PRIMARY KEY,"
        "  slug TEXT NOT NULL UNIQUE,"
        "  name TEXT NOT NULL,"
        "  status TEXT NOT NULL DEFAULT 'active',"    ; active | suspended
        "  plan TEXT NOT NULL DEFAULT 'trial',"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       ;; users: home org (NULL = instance-level, i.e. the superadmin belongs to no
       ;; company) + the org-level role key (NULL = ordinary user, no org rights)
       "ALTER TABLE users ADD COLUMN org_id TEXT"
       "ALTER TABLE users ADD COLUMN org_role_key TEXT"
       "CREATE INDEX idx_users_org ON users(org_id)")

      ;; ---- teams.org_id + UNIQUE(org_id, slug) --------------------------------
      (case (db-dialect conn)
        [(postgresql)
         (exec* conn
          "ALTER TABLE teams ADD COLUMN org_id TEXT"
          "ALTER TABLE teams DROP CONSTRAINT IF EXISTS teams_slug_key"
          "ALTER TABLE teams ADD CONSTRAINT teams_org_slug_key UNIQUE (org_id, slug)")]
        [else
         ;; SQLite: rebuild. `teams` is small (one row per team) and this runs
         ;; inside the migration runner's transaction.
         (exec* conn
          (string-append
           "CREATE TABLE teams_new ("
           "  id TEXT PRIMARY KEY,"
           "  org_id TEXT,"
           "  slug TEXT NOT NULL,"
           "  name TEXT NOT NULL,"
           "  status TEXT NOT NULL DEFAULT 'active',"
           "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
           "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
           "  UNIQUE(org_id, slug))")
          (string-append
           "INSERT INTO teams_new (id, org_id, slug, name, status, created_at, updated_at) "
           "SELECT id, NULL, slug, name, status, created_at, updated_at FROM teams")
          "DROP TABLE teams"
          "ALTER TABLE teams_new RENAME TO teams")])
      (query-exec conn "CREATE INDEX idx_teams_org ON teams(org_id)")

      ;; ---- backfill: every pre-existing team/user joins the implicit org ------
      ;; An upgraded single-tenant deployment keeps working unchanged: one org,
      ;; everyone in it.
      (when (query-maybe-value conn "SELECT id FROM teams LIMIT 1")
        (define oid "org-default-0000000000000000000")
        (query-exec conn
          "INSERT INTO orgs (id, slug, name, plan) VALUES (?, 'default', 'Default Organization', 'self-hosted')"
          oid)
        (query-exec conn "UPDATE teams SET org_id = ? WHERE org_id IS NULL" oid)
        (query-exec conn "UPDATE users SET org_id = ? WHERE org_id IS NULL AND is_operator = 0" oid)))))

;; 0017 — workflow engine (slice 46): plugins that process in steps. Three tables:
;; the published DEFINITION (a validated spec document — the public contract, see
;; docs/design/workflow-engine.md), a RUN of one, and that run's STEPS. Each step
;; is executed as a scheduler job, so `jobs` carries the durability and `job_id`
;; is the join back to it. No org_id: a team belongs to exactly one org (TEN-2),
;; so the org is derivable and a second source of truth would only drift.
(define m-0017-workflows
  (migration "0017-workflows"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE workflow_defs ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  slug TEXT NOT NULL,"
        "  version INTEGER NOT NULL DEFAULT 1,"
        "  source TEXT NOT NULL DEFAULT 'db',"          ; db | plugin:<id> | builtin
        "  spec TEXT NOT NULL,"                          ; the validated spec document
        "  status TEXT NOT NULL DEFAULT 'active',"       ; active | archived
        "  created_by TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  UNIQUE(team_id, slug, version))")
       "CREATE INDEX idx_wf_defs_team ON workflow_defs(team_id)"

       (string-append
        "CREATE TABLE workflow_runs ("
        "  id TEXT PRIMARY KEY,"
        "  def_id TEXT NOT NULL,"
        "  team_id TEXT NOT NULL,"
        "  user_id TEXT NOT NULL,"                       ; the pinned principal
        "  status TEXT NOT NULL DEFAULT 'running',"      ; running|waiting|done|error|canceled
        "  input TEXT NOT NULL DEFAULT '{}',"
        "  output TEXT,"
        "  error TEXT,"
        "  cursor_json TEXT NOT NULL DEFAULT '{}',"      ; not `cursor` — reserved-word-adjacent
        "  steps_used INTEGER NOT NULL DEFAULT 0,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  started_at TEXT,"
        "  finished_at TEXT)")
       "CREATE INDEX idx_wf_runs_team ON workflow_runs(team_id)"
       "CREATE INDEX idx_wf_runs_def ON workflow_runs(def_id)"

       (string-append
        "CREATE TABLE workflow_steps ("
        "  id TEXT PRIMARY KEY,"
        "  run_id TEXT NOT NULL,"
        "  parent_id TEXT,"                              ; set on a `map` child: its fan-out step row
        "  step_id TEXT NOT NULL,"                       ; the id inside the spec ("<map>#<i>" for a child)
        "  seq INTEGER NOT NULL DEFAULT 0,"
        "  status TEXT NOT NULL DEFAULT 'queued',"       ; queued|running|done|error
        "  attempt INTEGER NOT NULL DEFAULT 1,"
        "  job_id TEXT,"
        "  input TEXT,"
        "  output TEXT,"
        "  error TEXT,"
        "  started_at TEXT,"
        "  finished_at TEXT)")
       "CREATE INDEX idx_wf_steps_run ON workflow_steps(run_id)"
       "CREATE INDEX idx_wf_steps_parent ON workflow_steps(parent_id)"))))

;; 0018 — the user's own language (slice 47). i18n has always been request-scoped
;; (Accept-Language); this is the durable preference a workflow can bind to as
;; ${principal.locale}, so "translate back into the user's language" is a property
;; of the profile rather than of whichever browser started the run.
(define m-0018-user-locale
  (migration "0018-user-locale"
    (lambda (conn)
      (exec* conn "ALTER TABLE users ADD COLUMN locale TEXT NOT NULL DEFAULT 'en'"))))

;; 0019 — the document repository (slice 49). Binary documents of any format, with
;; the same ownable-resource shape as notes and documents (team_id + owner_user_id +
;; visibility) so `can?` governs them with no new authorization code.
;;
;; Two tables, because an overwrite must not destroy what it replaces: the object is
;; the stable identity a grant and a URL point at, and each write appends a version.
;; `current_version_id` is what a plain read resolves to.
;;
;; The bytes are NOT here. A version stores the sha-256 of its content and the blob
;; store holds it under that digest (DOC-5) — which is why two identical uploads cost
;; one copy, and why the database stays small enough to back up.
;;
;; `key` is the path within the team, unique per team among live objects. SQLite and
;; PostgreSQL both honour a partial unique index, which is what lets a deleted key be
;; reused without a tombstone dance.
(define m-0019-repo
  (migration "0019-repo"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE repo_objects ("
        "  id TEXT PRIMARY KEY,"
        "  org_id TEXT NOT NULL,"                      ; the dedup + isolation namespace (DOC-6)
        "  team_id TEXT NOT NULL,"
        "  owner_user_id TEXT NOT NULL,"
        "  visibility TEXT NOT NULL DEFAULT 'team',"   ; private | team | shared
        "  key TEXT NOT NULL,"
        "  current_version_id TEXT,"
        "  deleted_at TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_repo_objects_team ON repo_objects(team_id)"
       "CREATE UNIQUE INDEX idx_repo_objects_key ON repo_objects(team_id, key) WHERE deleted_at IS NULL"

       (string-append
        "CREATE TABLE repo_versions ("
        "  id TEXT PRIMARY KEY,"
        "  object_id TEXT NOT NULL,"
        "  seq INTEGER NOT NULL DEFAULT 1,"
        "  digest TEXT NOT NULL,"                      ; sha-256, lowercase hex — the blob's address
        "  size INTEGER NOT NULL DEFAULT 0,"
        "  content_type TEXT NOT NULL DEFAULT 'application/octet-stream',"
        "  filename TEXT NOT NULL DEFAULT '',"
        "  created_by TEXT NOT NULL,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_repo_versions_object ON repo_versions(object_id)"
       ;; the refcount query behind "is this blob still referenced by anyone?"
       "CREATE INDEX idx_repo_versions_digest ON repo_versions(digest)"))))

;; 0020 — S3 credentials and multipart uploads (slice 52).
;;
;; SigV4 is an HMAC keyed by the secret, so VERIFYING a signature requires holding
;; the secret. The api_tokens scheme — SHA-1 of the token, prefix kept for display —
;; cannot be reused: there is no way to check an HMAC against a hash. So this is a
;; separate credential kind with a recoverable secret, and that is a real and stated
;; downgrade. Precedent and trust boundary are the same as users.totp_secret, which
;; is recoverable for exactly the same reason (TOTP also needs the raw value).
;; Scopes work as they do for api_tokens (RBAC-4): issuer permissions ∩ scopes.
;;
;; Multipart is not optional — aws-cli switches to it above 8 MiB, so `aws s3 cp` of
;; any real document uses it. Parts arrive concurrently and OUT OF ORDER, so each is
;; its own row and the object is assembled at Complete; nothing is ever appended to a
;; growing blob.
(define m-0020-s3
  (migration "0020-s3"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE repo_credentials ("
        "  id TEXT PRIMARY KEY,"
        "  user_id TEXT NOT NULL,"
        "  team_id TEXT NOT NULL,"
        "  name TEXT,"
        "  access_key_id TEXT NOT NULL UNIQUE,"
        "  secret_key TEXT NOT NULL,"
        "  scopes TEXT NOT NULL DEFAULT '[]',"
        "  status TEXT NOT NULL DEFAULT 'active',"
        "  last_used_at TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_repo_creds_team ON repo_credentials(team_id)"

       (string-append
        "CREATE TABLE repo_uploads ("
        "  id TEXT PRIMARY KEY,"                     ; the S3 UploadId
        "  org_id TEXT NOT NULL,"
        "  team_id TEXT NOT NULL,"
        "  user_id TEXT NOT NULL,"
        "  key TEXT NOT NULL,"
        "  content_type TEXT NOT NULL DEFAULT 'application/octet-stream',"
        "  visibility TEXT,"                         ; NULL = leave an existing object alone
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_repo_uploads_team ON repo_uploads(team_id)"

       (string-append
        "CREATE TABLE repo_upload_parts ("
        "  id TEXT PRIMARY KEY,"
        "  upload_id TEXT NOT NULL,"
        "  part_number INTEGER NOT NULL,"
        "  digest TEXT NOT NULL,"                    ; each part is a blob in its own right
        "  size INTEGER NOT NULL DEFAULT 0,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  UNIQUE(upload_id, part_number))")         ; a retried part replaces, never duplicates
       "CREATE INDEX idx_repo_parts_upload ON repo_upload_parts(upload_id)"))))

;; 0021 — extracted document text (slice 54). One row per repository object,
;; holding the text pulled out of its CURRENT version so search can match a PDF by
;; what it says, not just what it is called. Re-extraction replaces the row when the
;; version changes; deleting the object deletes the row (repo-delete! does it — no
;; FK cascade, SQLite portability).
;;
;; The text lives HERE and not in a blob because it is a search index, not a
;; document: it is derived, capped, and disposable — dropping the table loses
;; nothing that a re-run of the indexing workflow cannot rebuild.
(define m-0021-repo-text
  (migration "0021-repo-text"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE repo_text ("
        "  object_id TEXT PRIMARY KEY,"
        "  version_id TEXT NOT NULL,"       ; which version this text came from
        "  content TEXT NOT NULL DEFAULT '',"
        "  extracted_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")))))

;; 0022 — the DOC-14 fold (slice 55): `documents` rows become repository objects.
;;
;; A text document IS a document — an object whose content type is text/markdown.
;; Keeping two tables meant two permission families, two tabs, and a search that had
;; to know both. This migration ends that: each live row becomes a repo_object (SAME
;; id, so resource grants and every client-held reference survive), its body becomes
;; a content-addressed blob, its title rides in the version's `filename`, and its
;; text lands in repo_text so search never skips a beat. Then the table is dropped —
;; /api/documents lives on as a shim over the repository.
;;
;; This is the one migration that touches the FILESYSTEM, and deliberately so: the
;; body has to become a blob, and pretending otherwise would leave megabytes of
;; markdown in a TEXT column forever. On a fresh database the loop body never runs
;; and no file is written. The blob store in effect at migration time is the
;; built-in one — plugins (rs3) load later — and both write the identical layout.
(define m-0022-fold-documents
  (migration "0022-fold-documents"
    (lambda (conn)
      ;; probe before joining: on an EMPTY table there is nothing to fold, and the
      ;; org join must not even be prepared — a test that replays migrations out of
      ;; order can reach this with a pre-0016 teams table, and an empty fold should
      ;; be a no-op there, not a missing-column error
      (define n (query-value conn "SELECT COUNT(*) FROM documents"))
      (define rows
        (if (zero? n) '()
            (query-rows conn
              (string-append "SELECT d.id, d.team_id, d.owner_user_id, d.visibility, d.title, "
                             "d.content, d.created_at, d.updated_at, t.org_id "
                             "FROM documents d JOIN teams t ON t.id = d.team_id"))))
      (for ([r (in-list rows)])
        (define id    (vector-ref r 0))
        (define team  (vector-ref r 1))
        (define owner (vector-ref r 2))
        (define vis   (vector-ref r 3))
        (define title (let ([v (vector-ref r 4)]) (if (sql-null? v) "" v)))
        (define body  (let ([v (vector-ref r 5)]) (if (sql-null? v) "" v)))
        (define created (vector-ref r 6))
        (define updated (vector-ref r 7))
        (define org   (vector-ref r 8))
        ;; documents/<slug>-<id8>.md — the slug is for humans, the id suffix is what
        ;; makes it unique (titles never were)
        (define slug
          (let* ([lo (string-downcase title)]
                 [cleaned (regexp-replace* #px"[^a-z0-9]+" lo "-")]
                 [trimmed (string-trim cleaned "-")])
            (if (string=? trimmed "")
                "untitled"
                (substring trimmed 0 (min 60 (string-length trimmed))))))
        (define key (format "documents/~a-~a.md" slug (substring id 0 8)))
        (define bytes (string->bytes/utf-8 body))
        (define digest (digest-of-bytes bytes))
        (blob-put! org digest (open-input-bytes bytes) (bytes-length bytes))
        (define vid (new-id))
        (query-exec conn
          (string-append "INSERT INTO repo_objects "
                         "(id, org_id, team_id, owner_user_id, visibility, key, "
                         " current_version_id, created_at, updated_at) "
                         "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
          id org team owner vis key vid created updated)
        (query-exec conn
          (string-append "INSERT INTO repo_versions "
                         "(id, object_id, seq, digest, size, content_type, filename, created_by, created_at) "
                         "VALUES (?, ?, 1, ?, ?, 'text/markdown', ?, ?, ?)")
          vid id digest (bytes-length bytes) title owner created)
        ;; markdown extracts to itself: the content stays searchable across the fold
        (query-exec conn
          "INSERT INTO repo_text (object_id, version_id, content) VALUES (?, ?, ?)"
          id vid body))
      ;; grants follow the resource — the object kept its id, so only the type moves
      (query-exec conn
        "UPDATE resource_grants SET resource_type = 'repo' WHERE resource_type = 'documents'")
      (exec* conn "DROP TABLE documents"))))

;; 0023 — instance settings (branding). A generic key/value document store for
;; instance-wide configuration, so the NEXT such setting needs code, not a
;; migration. `key` is the primary key; `value` is a JSON document.
(define m-0023-instance-settings
  (migration "0023-instance-settings"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE instance_settings ("
        "  key TEXT PRIMARY KEY,"
        "  value TEXT NOT NULL,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")))))

;; 0024 — the Localization Manager's working surface (the flagship tool).
;;
;; The JSON catalogs under `locales/` remain the SHIPPING ARTIFACT: they are what
;; the runtime loads, what git diffs, and what `telemachus-localize check` gates.
;; These tables are the WORKFLOW around them — who drafted a string, who reviewed
;; it, whether the English moved since. Import pulls the catalogs in, export writes
;; them back. Nothing here is read on the request path.
;;
;; Deliberately NOT team-scoped, unlike most features. The artifact being
;; translated is the instance's OWN catalog on disk; two teams holding different
;; opinions about `ja.json` could not both be right. Access is governed by the
;; `localization:read|translate|review|manage` permissions, which already existed
;; in the RBAC catalog. (The design doc says "team-scoped like every other
;; feature", but its own data shapes carry no team_id — the shapes win.)
(define m-0024-l10n
  (migration "0024-l10n"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE l10n_messages ("
        "  id TEXT PRIMARY KEY,"
        "  msg_key TEXT NOT NULL UNIQUE,"          ; the catalog id, e.g. http.forbidden
        "  namespace TEXT NOT NULL DEFAULT '',"    ; derived: the segment before the first dot
        "  source_text TEXT NOT NULL,"
        "  source_hash TEXT NOT NULL,"             ; sha1 of source_text; moves when English moves
        "  first_seen_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  deprecated INTEGER NOT NULL DEFAULT 0)")
       "CREATE INDEX idx_l10n_messages_ns ON l10n_messages(namespace)"
       (string-append
        "CREATE TABLE l10n_translations ("
        "  id TEXT PRIMARY KEY,"
        "  message_id TEXT NOT NULL,"
        "  locale TEXT NOT NULL,"
        "  text TEXT NOT NULL DEFAULT '',"
        ;; drafted | machine | needs_review | approved.
        ;; `missing` and `stale` are DERIVED, never stored: missing is the absence
        ;; of a row (or empty text), stale is source_hash_at <> the message's
        ;; current source_hash. Storing either would let a row disagree with the
        ;; base catalog, which is the one thing this table must never do.
        "  status TEXT NOT NULL DEFAULT 'drafted',"
        "  translated_by TEXT,"
        "  reviewed_by TEXT,"
        "  source_hash_at TEXT NOT NULL DEFAULT '',"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  UNIQUE(message_id, locale))")
       "CREATE INDEX idx_l10n_translations_locale ON l10n_translations(locale, status)"))))

;; 0025 — document sharing (slice 56, DSH-3 / DSH-5): expiring grants and
;; derivation provenance.
(define m-0025-sharing
  (migration "0025-sharing"
    (lambda (conn)
      (exec* conn
       ;; Epoch seconds, portable across dialects, like the quota ledger's windows.
       ;; NULL means never. Expired rows are IGNORED by has-grant?, never deleted:
       ;; they are the audit trail of who was given what (DSH-3).
       ;; BIGINT, not INTEGER: on Postgres INTEGER is int4 and an expiry past 2038
       ;; (the smoke uses 2099) fails with "cannot convert given value to SQL
       ;; type … expected: int32?". SQLite treats both as integer affinity.
       "ALTER TABLE resource_grants ADD COLUMN expires_at BIGINT"
       ;; A derived document (a translation, an extraction, a filled form) records
       ;; what it was made from and by which run. Visibility and grants were COPIED
       ;; from the source at creation; this row is the only link that remains.
       (string-append
        "CREATE TABLE repo_derivations ("
        "  id TEXT PRIMARY KEY,"
        "  object_id TEXT NOT NULL,"            ; the derived document
        "  version_id TEXT,"
        "  source_object_id TEXT NOT NULL,"
        "  source_version_id TEXT,"
        "  run_id TEXT,"
        "  step_id TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_repo_derivations_object ON repo_derivations(object_id)"
       "CREATE INDEX idx_repo_derivations_source ON repo_derivations(source_object_id)"))))

;; 0026 — upload triggers (slice 58, DWF-1…3): "when a document matching this
;; lands, run that workflow with it".
(define m-0026-doc-triggers
  (migration "0026-doc-triggers"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE doc_triggers ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  workflow_slug TEXT NOT NULL,"
        "  enabled INTEGER NOT NULL DEFAULT 1,"
        "  match_prefix TEXT NOT NULL DEFAULT '',"    ; key prefix, '' = any
        "  match_types TEXT NOT NULL DEFAULT '',"     ; comma-separated content types, '' = any
        "  input TEXT NOT NULL DEFAULT '{}',"         ; JSON merged into the run's input
        "  fire_on_derived INTEGER NOT NULL DEFAULT 0,"
        "  created_by TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_doc_triggers_team ON doc_triggers(team_id)"
       ;; exactly-once per VERSION: the primary key is the idempotency key. A row
       ;; with run_id NULL and an error is a fire that could not start (the
       ;; uploader's key lacked workflows:run, the workflow was unpublished) — kept,
       ;; so the trigger's history says why nothing happened.
       (string-append
        "CREATE TABLE doc_trigger_fires ("
        "  trigger_id TEXT NOT NULL,"
        "  version_id TEXT NOT NULL,"
        "  object_id TEXT NOT NULL,"
        "  run_id TEXT,"
        "  error TEXT,"
        "  fired_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  fired_ms BIGINT NOT NULL DEFAULT 0,"      ; epoch ms: CURRENT_TIMESTAMP is seconds, and "newest first" needs an order
        "  PRIMARY KEY (trigger_id, version_id))")
       "CREATE INDEX idx_doc_trigger_fires_object ON doc_trigger_fires(object_id)"))))

;; 0027 — the knowledge graph (slice 61, KG-1…4): entities, relations, and the
;; mentions that bind each to the document and version that asserted it.
(define m-0027-kg
  (migration "0027-kg"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE kg_entities ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  type TEXT NOT NULL,"                 ; open vocabulary with a starter set
        "  name TEXT NOT NULL,"
        "  name_norm TEXT NOT NULL,"            ; lower-cased, whitespace-collapsed, suffixes dropped
        "  description TEXT NOT NULL DEFAULT '',"
        "  first_seen_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  UNIQUE(team_id, type, name_norm))")
       "CREATE INDEX idx_kg_entities_team_name ON kg_entities(team_id, name_norm)"
       (string-append
        "CREATE TABLE kg_relations ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  subject_id TEXT NOT NULL,"
        "  predicate TEXT NOT NULL,"            ; lower_snake_case, the extractor's own word
        "  object_id TEXT NOT NULL,"
        "  first_seen_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  UNIQUE(team_id, subject_id, predicate, object_id))")
       "CREATE INDEX idx_kg_relations_subject ON kg_relations(subject_id)"
       "CREATE INDEX idx_kg_relations_object ON kg_relations(object_id)"
       ;; exactly one of entity_id / relation_id is set. A mention is the join that
       ;; makes the graph a VIEW over the documents: keyed to the version that
       ;; asserted it, filtered per row by can? on the object, gone when it is.
       (string-append
        "CREATE TABLE kg_mentions ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  entity_id TEXT,"
        "  relation_id TEXT,"
        "  object_id TEXT NOT NULL,"
        "  version_id TEXT NOT NULL,"
        "  snippet TEXT NOT NULL DEFAULT '',"
        "  extracted_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_kg_mentions_entity ON kg_mentions(entity_id)"
       "CREATE INDEX idx_kg_mentions_relation ON kg_mentions(relation_id)"
       "CREATE INDEX idx_kg_mentions_object ON kg_mentions(object_id)"
       ;; the marker that makes "unextracted" answerable: a document with no
       ;; entities in it would otherwise be listed forever. The design's "three
       ;; tables plus nothing" did not account for the empty document.
       (string-append
        "CREATE TABLE kg_extractions ("
        "  object_id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  version_id TEXT NOT NULL,"
        "  entities INTEGER NOT NULL DEFAULT 0,"
        "  relations INTEGER NOT NULL DEFAULT 0,"
        "  extracted_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")))))

;; 0028 — pull-model executors (slice 66, PULL-1…6): the executor registry
;; becomes a table (API-created; the env-configured push ones stay in memory), a
;; job may be held by a remote executor under a lease, and a job may be a
;; sub-job of the job that spawned it.
(define m-0028-executors
  (migration "0028-executors"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE executors ("
        "  id TEXT PRIMARY KEY,"
        "  org_id TEXT,"                          ; TEN-2e: NULL = instance-wide
        "  name TEXT NOT NULL,"
        "  mode TEXT NOT NULL DEFAULT 'pull',"     ; pull | push
        "  url TEXT,"                             ; push only
        "  model TEXT,"
        "  secret_key TEXT,"                      ; push only; SigV4-style trust boundary as repo_credentials
        "  capabilities TEXT NOT NULL DEFAULT '{}',"   ; {kinds:[…], models:[…]}
        "  token_id TEXT,"                        ; the worker token (pull only)
        "  status TEXT NOT NULL DEFAULT 'active',"    ; active | retired
        "  last_seen_at BIGINT,"                  ; epoch seconds, from claims and heartbeats
        "  created_by TEXT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_executors_name ON executors(name)"
       "CREATE INDEX idx_executors_token ON executors(token_id)"
       "ALTER TABLE jobs ADD COLUMN executor_id TEXT"
       "ALTER TABLE jobs ADD COLUMN lease_until BIGINT"
       "ALTER TABLE jobs ADD COLUMN attempt INTEGER NOT NULL DEFAULT 1"
       "ALTER TABLE jobs ADD COLUMN requirements TEXT NOT NULL DEFAULT '{}'"
       "ALTER TABLE jobs ADD COLUMN parent_job_id TEXT"
       "CREATE INDEX idx_jobs_lease ON jobs(status, lease_until)"))))
;; TEN-2d (slice 68): a company may own a hostname. The console served on that
;; host wears the company's branding before anyone signs in. NULL = no hostname;
;; the unique index lets many NULLs coexist on both dialects.
(define m-0029-org-domain
  (migration "0029-org-domain"
    (lambda (conn)
      (exec* conn
       "ALTER TABLE orgs ADD COLUMN domain TEXT"
       "CREATE UNIQUE INDEX idx_orgs_domain ON orgs(domain)"))))

;; issue #26: a second factor needs a way back in. A TOTP seed cannot be rotated
;; by using it, and a lost authenticator otherwise needs an operator — on a
;; single-admin instance, nobody. Recovery codes ARE hashable (they are compared,
;; not computed from), so unlike the seed they are stored as hashes.
(define m-0030-recovery-codes
  (migration "0030-recovery-codes"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE user_recovery_codes ("
        "  id TEXT PRIMARY KEY,"
        "  user_id TEXT NOT NULL,"
        "  code_hash TEXT NOT NULL,"
        "  used_at TEXT,"                       ; NULL = still spendable; a row is never deleted on use
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_recovery_user ON user_recovery_codes(user_id)"
       "CREATE UNIQUE INDEX idx_recovery_hash ON user_recovery_codes(code_hash)"))))

;; issue #24: a fencing token per claim. A lease can expire while the original run
;; is still alive and finishing; the reaper re-queues the job, someone claims it
;; again, and the first run's late result would still pass a check that only asks
;; "is this row running, and is it mine?" — because the SAME holder may be the one
;; who re-claimed it. The token changes on every claim, so a late write from a
;; previous attempt cannot match.
(define m-0031-claim-token
  (migration "0031-claim-token"
    (lambda (conn)
      (exec* conn
       "ALTER TABLE jobs ADD COLUMN claim_token TEXT"))))


;; SEC-1 (issue #38): sessions get an inactivity timeout and an absolute cap, and
;; enforcing either one needs three things the table never carried.
;;
;;   kind             'session' | 'api' | 'worker'. An idle timeout belongs to an
;;                    INTERACTIVE session and must never touch a machine token: a
;;                    batch job that runs weekly is idle by design. `name` cannot
;;                    stand in for this — a login is named "login", but a member
;;                    added to a team gets a session with no name at all.
;;   created_epoch    the absolute clock. `created_at` is TEXT CURRENT_TIMESTAMP,
;;   last_used_epoch  the idle clock.   whose FORMAT DIFFERS BY DIALECT (SQLite
;;                    "2026-08-21 04:16:09" vs Postgres "…225696-07"), so any rule
;;                    that compared it would be invisible on one and wrong on the
;;                    other. Epoch seconds, like expires_at and the quota windows.
;;
;; Existing rows default to 'api', NOT 'session'. They include worker tokens and
;; customers' machine credentials, and silently idling those out is a far worse
;; upgrade than letting pre-upgrade browser sessions run to their 30-day expiry.
;; Same call as issue #13 made with a NULL expiry: an upgrade locks nobody out.
(define m-0032-session-policy
  (migration "0032-session-policy"
    (lambda (conn)
      (exec* conn
       "ALTER TABLE api_tokens ADD COLUMN kind TEXT NOT NULL DEFAULT 'api'"
       "ALTER TABLE api_tokens ADD COLUMN created_epoch BIGINT"
       "ALTER TABLE api_tokens ADD COLUMN last_used_epoch BIGINT"))))

;; issue #47: `at` is CURRENT_TIMESTAMP, one-second resolution on SQLite, and `id`
;; is a random UUID — so two entries written in the same second came back in an
;; order unrelated to what happened, and a decision could read before the
;; assessment that caused it.
;;
;; `at_us` is epoch MICROSECONDS, and the writer bumps it so that it strictly
;; increases within a process. Milliseconds were tried first and were not enough:
;; five writes in a test loop landed in the same millisecond, which is also what
;; a burst of real audit events does. A number sorts the same on both dialects,
;; unlike the text timestamp beside it.
(define m-0033-audit-seq
  (migration "0033-audit-seq"
    (lambda (conn)
      (exec* conn
       "ALTER TABLE audit_log ADD COLUMN at_us BIGINT"
       "CREATE INDEX idx_audit_team_us ON audit_log(team_id, at_us)"))))

(define m-0034-reviews
  (migration "0034-reviews"
    (lambda (conn)
      (exec* conn
       (string-append
        "CREATE TABLE reviews ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  run_id TEXT,"                           ; NULL = a review not produced by a run (LAY-1, not built yet)
        "  step_row_id TEXT,"                      ; workflow_steps.id — the parked step
        "  step_id TEXT,"                          ; the step's id in the spec
        "  title TEXT NOT NULL,"
        "  instructions TEXT,"
        "  subject TEXT NOT NULL DEFAULT '{}',"    ; JSON — what is under review
        "  checklist TEXT NOT NULL DEFAULT '[]',"  ; JSON — the evaluation axes to answer
        "  four_eyes INTEGER NOT NULL DEFAULT 0,"
        ;; whose work this is. NULL means nobody's — an AI-produced output has no
        ;; human author, which is why anyone with the permission may decide it
        ;; (the Localization Manager's rule for a machine draft, generalised).
        "  author_user_id TEXT,"
        "  status TEXT NOT NULL DEFAULT 'pending',"   ; pending | decided | canceled
        "  verdict TEXT,"                             ; approve | revise | reject
        "  rationale TEXT,"
        "  answers TEXT NOT NULL DEFAULT '{}',"       ; JSON — the checklist's answers
        "  requested_by TEXT,"
        "  decided_by TEXT,"
        ;; epoch MILLISECONDS, not CURRENT_TIMESTAMP: that is TEXT whose format
        ;; differs by dialect, and a queue orders by time (the trap LastModified
        ;; and the session clocks both set).
        "  requested_ms BIGINT NOT NULL,"
        "  decided_ms BIGINT,"
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
       "CREATE INDEX idx_reviews_queue ON reviews(team_id, status, requested_ms)"
       "CREATE INDEX idx_reviews_run ON reviews(run_id)"))))

(define m-0035-quota-bigint
  (migration "0035-quota-bigint"
    (lambda (conn)
      ;; issue #54: `limit_value INTEGER` is 64-bit on SQLite and 32-bit on
      ;; PostgreSQL, so a limit above 2,147,483,647 worked in development and
      ;; threw a raw SQL error in production — the dialect-divergence class this
      ;; codebase already watches for (`?` vs `$n`, CURRENT_TIMESTAMP's format).
      ;;
      ;; It is not a hypothetical ceiling: `storage.bytes` is a byte count, so any
      ;; storage quota above 2 GiB crosses it, and that is an ordinary number for
      ;; a team that keeps scans. Validating the input instead would have refused
      ;; a legitimate configuration, so the column grows.
      (case (db-dialect conn)
        [(postgresql)
         (exec* conn "ALTER TABLE quota_limits ALTER COLUMN limit_value TYPE BIGINT")]
        [else
         ;; SQLite's INTEGER is already up to 8 bytes — nothing to widen.
         (void)]))))

(define m-0036-object-metadata
  (migration "0036-object-metadata"
    (lambda (conn)
      (exec* conn
       ;; LAY-4: team-defined metadata ON the object. repo_objects carried org,
       ;; team, owner, visibility and key and nothing a team could define, so
       ;; project / location / period / status / responsible person had nowhere to
       ;; live and Layer 3 had nothing to aggregate over. A blob rather than a
       ;; column per field, for the reason the prospect attributes blob is one:
       ;; adding a field must not need a migration.
       "ALTER TABLE repo_objects ADD COLUMN attributes TEXT NOT NULL DEFAULT '{}'"
       ;; LAY-5: where the text CAME FROM. An extractor that reads a scan knows the
       ;; page and the region of every run it recovered, and all of it was thrown
       ;; away at the seam. Keeping it turns review from "source left, output
       ;; right" into "click the value, jump to the region it came from" — and it
       ;; cannot be added later without re-processing every document ever ingested,
       ;; which is why the column exists before any extractor fills it.
       "ALTER TABLE repo_text ADD COLUMN spans TEXT NOT NULL DEFAULT '[]'"))))

(define m-0037-review-chain
  (migration "0037-review-chain"
    (lambda (conn)
      (exec* conn
       ;; LAY-11: tamper-EVIDENCE on the decision record. The audit log is
       ;; append-only by convention and ordered to the microsecond, but nothing
       ;; proved a row had not been edited afterwards, and for an administrative
       ;; audit that is the difference between a record and evidence.
       ;;
       ;; Each decision hashes its own fields together with the previous
       ;; decision's hash, per team, so altering one breaks every link after it.
       ;; Rows decided before this migration have NULL and are simply outside the
       ;; chain — the chain starts where it starts rather than claiming to cover
       ;; history it cannot vouch for.
       "ALTER TABLE reviews ADD COLUMN prev_hash TEXT"
       "ALTER TABLE reviews ADD COLUMN hash TEXT"
       "CREATE INDEX idx_reviews_chain ON reviews(team_id, decided_ms)"))))

(define m-0038-job-runtime
  (migration "0038-job-runtime"
    (lambda (conn)
      ;; SCHED-9: the platform caps how long a job may run, and the cap needs a
      ;; comparable start time. `started_at` is TEXT CURRENT_TIMESTAMP, whose
      ;; format differs by dialect (SQLite `2026-08-21 04:16:09`, Postgres
      ;; `…225696-07`), so comparing against it would be invisible on one and
      ;; wrong on the other — the trap LastModified, the session clocks and
      ;; review-stats' ?since all set. Epoch seconds, like lease_until beside it.
      (exec* conn "ALTER TABLE jobs ADD COLUMN started_epoch BIGINT"))))

(define m-0039-upload-age
  (migration "0039-upload-age"
    (lambda (conn)
      ;; An abandoned multipart upload is reapable now (issue #54), and reaping
      ;; needs an age. `created_at` on both tables is TEXT CURRENT_TIMESTAMP,
      ;; whose format differs by dialect, so an age computed from it would be
      ;; invisible on SQLite and wrong on PostgreSQL — the same trap migration
      ;; 0038 names. Epoch seconds.
      ;;
      ;; TWO columns, because the clock that matters is the LAST PART's arrival,
      ;; not the create time: a 2 GB upload over a bad link legitimately takes
      ;; hours, and reaping one that is still making progress would be a new bug
      ;; in place of the old one. The create time is the fallback for an upload
      ;; that never sent a part at all.
      (exec* conn "ALTER TABLE repo_uploads ADD COLUMN created_epoch BIGINT")
      (exec* conn "ALTER TABLE repo_upload_parts ADD COLUMN created_epoch BIGINT")
      ;; Rows that predate this column have no age the reaper can trust, so they
      ;; are stamped NOW rather than left NULL: an upload in flight across the
      ;; upgrade gets a fresh clock (it may be reaped one horizon late, which is
      ;; harmless) instead of being read as infinitely old and dropped from under
      ;; a client that is still sending parts.
      (query-exec conn "UPDATE repo_uploads SET created_epoch = ? WHERE created_epoch IS NULL"
                  (current-seconds))
      (query-exec conn "UPDATE repo_upload_parts SET created_epoch = ? WHERE created_epoch IS NULL"
                  (current-seconds)))))

(define m-0040-executor-state
  (migration "0040-executor-state"
    (lambda (conn)
      ;; A worker can SAY what it is doing (issue #58). Health was derived from
      ;; `last_seen_at` alone, so a box that was busy, or deliberately drained by
      ;; an operator, looked exactly like an idle one.
      ;;
      ;; This is a SECOND question, not a better answer to the first. `status`
      ;; asks "is this host alive"; `worker_state` asks "is it taking work", and
      ;; the two legitimately disagree — a paused worker is alive and refusing.
      ;; Folding them into one column is the mistake SCHED-8 had to undo on
      ;; `jobs.status`, which was answering "is this live" and "may its result
      ;; land" at once and could not express a cancellation until they diverged.
      ;;
      ;; Nullable, and nothing backfills it: an executor that has never reported
      ;; reads exactly as it did before this migration, so a third-party worker
      ;; written against the old wire keeps working and is not reported as paused
      ;; for its silence.
      (exec* conn "ALTER TABLE executors ADD COLUMN worker_state TEXT")
      ;; Epoch seconds, beside `last_seen_at`, which is already epoch. The TEXT
      ;; CURRENT_TIMESTAMP columns on this table differ by dialect — the trap
      ;; migrations 0038 and 0039 both name — and this one is compared against a
      ;; staleness horizon.
      (exec* conn "ALTER TABLE executors ADD COLUMN state_epoch BIGINT"))))

(define m-0041-job-queued-age
  (migration "0041-job-queued-age"
    (lambda (conn)
      ;; How long has this job been waiting? (FLEET-2, issue #70.) The queue's
      ;; depth says how much work is piled up; its AGE says whether anything is
      ;; moving, and an operator looking at a fleet asks the second one first.
      ;;
      ;; It needs a column because `jobs.created_at` is TEXT CURRENT_TIMESTAMP,
      ;; whose format differs by dialect (SQLite `2026-08-21 04:16:09`, Postgres
      ;; `...225696-07`) — so an age computed from it is invisibly wrong on one
      ;; of the two. The same trap migrations 0038, 0039 and 0040 each name, and
      ;; the same answer: epoch seconds.
      ;;
      ;; Nothing backfills it. A job queued before this migration reports its age
      ;; as `null` rather than as a number derived from nothing — PULL-11's rule
      ;; for an unreported worker state, and QUOTA-3's for an absent hold reason:
      ;; a field a reader learns to distrust is worse than no field.
      (exec* conn "ALTER TABLE jobs ADD COLUMN created_epoch BIGINT"))))

(define m-0042-executor-admin-state
  (migration "0042-executor-admin-state"
    (lambda (conn)
      ;; What the OPERATOR intends for this host (FLEET-3, issue #70).
      ;;
      ;; A THIRD column, and the reason is the reason 0040 gave for the second.
      ;; `status` asks "is this host alive", which only the platform can know.
      ;; `worker_state` asks "is it taking work", which only the worker can.
      ;; `admin_state` asks "do we WANT it taking work", which only the operator
      ;; can — and all three can legitimately disagree at once: a drained box
      ;; reporting `ready` is not a contradiction, it is a healthy machine being
      ;; held back, which is exactly the state an operator drains one into.
      ;; Folding intent into either of the other two would lose that.
      ;;
      ;; Before this the only lever was DELETE /api/executors/<id>, which revokes
      ;; the worker token: taking a flaky machine out of rotation for ten minutes
      ;; meant re-provisioning it afterwards.
      ;;
      ;; Nullable, nothing backfills it, and NULL reads as `active`: every
      ;; existing executor keeps taking work exactly as it did.
      (exec* conn "ALTER TABLE executors ADD COLUMN admin_state TEXT"))))

(define m-0043-job-release
  (migration "0043-job-release"
    (lambda (conn)
      ;; A worker may hand a job BACK without spending an attempt (issue #61).
      ;;
      ;; Before this a worker that claimed a job and then found it could not run
      ;; it had two ways out, and both were lies: fail it, which blames the job
      ;; for the worker's problem and spends one of its three attempts, or go
      ;; quiet and let the lease reap it, which also spends one. "I claimed this
      ;; and then found I lack the model" is blameless, and three of them retired
      ;; a job that nothing was ever wrong with.
      ;;
      ;; `releases` is the count, which is what bounds a release LOOP: with the
      ;; attempt counter deliberately untouched, nothing else would ever stop one.
      ;; `released_by` and `release_after` are the cool-off — the executor that
      ;; just let go is not offered this job again until the horizon passes,
      ;; while every OTHER worker may take it immediately.
      ;;
      ;; Epoch seconds for the horizon, like every other time window here: the
      ;; TEXT CURRENT_TIMESTAMP columns differ by dialect, the trap migrations
      ;; 0038 through 0041 each name.
      ;;
      ;; All nullable, nothing backfilled: a job that has never been released
      ;; reads exactly as it did before.
      (exec* conn "ALTER TABLE jobs ADD COLUMN releases INTEGER")
      (exec* conn "ALTER TABLE jobs ADD COLUMN released_by TEXT")
      (exec* conn "ALTER TABLE jobs ADD COLUMN release_after BIGINT"))))

(define m-0044-job-purge
  (migration "0044-job-purge"
    (lambda (conn)
      ;; A settled job's payload and result can be PURGED on demand (issue #59).
      ;;
      ;; `jobs.payload` holds whatever a kind needs, and for the document
      ;; pipeline and `infer.chat` that is the document's own text; `result` holds
      ;; the model's reply. Nothing removed them, ever. The case that forced this
      ;; is a downstream application deleting a document a user never confirmed:
      ;; it can remove its own rows, and the text stayed here in a table nobody
      ;; reads after the run finished.
      ;;
      ;; WHY A COLUMN AT ALL, rather than just clearing the fields. `payload` is
      ;; NOT NULL DEFAULT '{}', so a purge sets it to '{}' — which is exactly what
      ;; a job with no payload looks like. Without a marker, "purged" and "never
      ;; had anything" are the same row, so nothing can tell an operator whether
      ;; a deletion request was honoured, and a retention sweep (#86) cannot skip
      ;; what it has already done. It is also the only thing that makes two
      ;; concurrent purges settle to ONE audit entry.
      ;;
      ;; Epoch seconds, like every other time column added since 0038: the TEXT
      ;; CURRENT_TIMESTAMP ones differ by dialect. Nullable, nothing backfilled —
      ;; a job that has never been purged reads exactly as it did before.
      (exec* conn "ALTER TABLE jobs ADD COLUMN purged_at BIGINT"))))

(define m-0045-legal-hold
  (migration "0045-legal-hold"
    (lambda (conn)
      ;; A LEGAL HOLD on an object: deletion by RULE is refused while it is set
      ;; (issue #86 r4's flag, built here because r3 needs it).
      ;;
      ;; WHY IT ARRIVES WITH THE RETENTION RULES rather than after them. A rule
      ;; that deletes on a schedule is a one-way door, and a hold is the only
      ;; thing that can stop one. Shipping the engine first and the veto later
      ;; means every instance that configures a rule in between has no way to
      ;; exempt a document under litigation — which is the single case holds
      ;; exist for. The full r4 surface (holds on a PREFIX, the release
      ;; workflow, its own audit trail) is still its own slice; this is the flag
      ;; and the veto.
      ;;
      ;; Epoch seconds when placed, NULL for no hold — like every time column
      ;; since 0038, because the TEXT CURRENT_TIMESTAMP ones differ by dialect.
      ;; Nothing is backfilled: no existing object is on hold.
      (exec* conn "ALTER TABLE repo_objects ADD COLUMN legal_hold BIGINT")
      ;; An object's AGE, for `max_age_days` (#86 r3). `repo_versions.created_at`
      ;; is TEXT CURRENT_TIMESTAMP and its format differs by dialect — the trap
      ;; migrations 0038 through 0041 each name — so an age computed from it is
      ;; invisibly wrong on one backend. Epoch seconds, stamped in repo-put!.
      ;;
      ;; NOTHING IS BACKFILLED, and the rule reads NULL as "age unknown, never
      ;; stale". The other direction is the worst bug this feature could have:
      ;; with `COALESCE(epoch, 0)` a pre-existing version reads as infinitely
      ;; old, so the first instance to configure a policy would delete every
      ;; document it already had. Unknown must mean exempt (0041 took the same
      ;; line: a pre-migration job reports `null`, never a guess).
      (exec* conn "ALTER TABLE repo_versions ADD COLUMN created_epoch BIGINT"))))

(define m-0046-audit-reads
  (migration "0046-audit-reads"
    (lambda (conn)
      ;; WHO READ A DOCUMENT (issue #84). `audit_log` carried actor, team, action,
      ;; resource and result — enough for "who changed this" and not enough for
      ;; "who viewed this, when, from where", which is the question a regulated
      ;; deployment is actually asked.
      ;;
      ;; Four columns, all nullable, nothing backfilled. A pre-0046 entry reports
      ;; them as absent rather than as a guess — 0041's line for
      ;; `oldest_queued_seconds`, and PULL-11's for a withdrawn worker state: a
      ;; field a reader learns to distrust is worse than no field.
      ;;
      ;; `org_id` is DENORMALIZED onto the entry rather than joined through the
      ;; team, deliberately. An export is "by org and date range" (r3), a team can
      ;; in principle be re-parented, and the audit log is the one table that must
      ;; still be readable when the rows it describes are gone — DEL-7 keeps it
      ;; through an erasure, so it cannot depend on a join to a deleted team.
      (exec* conn "ALTER TABLE audit_log ADD COLUMN org_id TEXT")
      ;; The CLIENT's address and agent, not the server's. #84's acceptance
      ;; criterion names "the redeeming client IP" specifically, because a
      ;; presigned link is followed by whoever was given it.
      (exec* conn "ALTER TABLE audit_log ADD COLUMN client_ip TEXT")
      (exec* conn "ALTER TABLE audit_log ADD COLUMN user_agent TEXT")
      ;; Correlates the several entries one request can write — a presigned GET
      ;; that is refused, retried and satisfied is three rows and one request.
      (exec* conn "ALTER TABLE audit_log ADD COLUMN request_id TEXT")
      ;; r6: "reads must not add more than one indexed insert". These two indexes
      ;; serve the reads an auditor makes, and neither is on the insert path
      ;; beyond the one write SQLite and Postgres both do per index. The export
      ;; (r3) scans by org and time; the per-document question scans by resource.
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_audit_org_time ON audit_log (org_id, at_us)")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_audit_resource ON audit_log (resource_type, resource_id, at_us)"))))

(define m-0047-audit-chain
  (migration "0047-audit-chain"
    (lambda (conn)
      ;; The hash chain (issue #84 r3). Each entry hashes its own fields together
      ;; with its predecessor's hash, PER ORG, so an entry altered in place or
      ;; removed from the middle breaks every link after it.
      ;;
      ;; Both nullable, and nothing is backfilled at migration time — the chain is
      ;; sealed by a SWEEP (`audit-chain-seal!`), not at insert. Two reasons, the
      ;; first a requirement: r6 caps a read at one indexed insert, and linking at
      ;; insert time means a SELECT for the org's head before every write, on the
      ;; path of every audited read. The second is correctness — two concurrent
      ;; writers would both claim the same head as their predecessor and FORK the
      ;; chain, which no lock fixes across replicas. One sweep in `at_us` order
      ;; cannot fork.
      (exec* conn "ALTER TABLE audit_log ADD COLUMN chain_prev TEXT")
      (exec* conn "ALTER TABLE audit_log ADD COLUMN chain_hash TEXT")
      ;; The sweep's own query: "which entries are not yet linked", oldest first.
      ;; Without this it is a full scan of the audit log on every tick.
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_audit_unsealed ON audit_log (org_id, chain_hash, at_us)"))))

(define m-0048-idempotency
  (migration "0048-idempotency"
    (lambda (conn)
      ;; Idempotency keys (issue #90). A retry after a timeout must not start a
      ;; second run, which is what it did.
      ;;
      ;; UNIQUE on (team_id, key) and NOT on (team_id, key, endpoint): one key is
      ;; one request. A client that sends the same key to two endpoints has made a
      ;; mistake and gets a 409; scoping per endpoint would accept it silently and
      ;; leave two records claiming one key.
      ;;
      ;; `response` holds the ORIGINAL answer as JSON text and `status_code` its
      ;; code, because the point of a retry is that the client never saw the first
      ;; answer — recomputing it would mean deciding what "the same answer again"
      ;; is, and for a run that has since finished that is a DIFFERENT answer.
      ;;
      ;; `created_epoch`, not a TEXT timestamp: the 24h window is compared in SQL,
      ;; and `CURRENT_TIMESTAMP`'s format differs by dialect — the trap migrations
      ;; 0038 through 0041 and 0046 each name.
      (exec* conn (string-append
        "CREATE TABLE idempotency_keys ("
        "  team_id TEXT NOT NULL,"
        "  key TEXT NOT NULL,"
        "  endpoint TEXT NOT NULL,"
        "  fingerprint TEXT NOT NULL,"
        "  response TEXT NOT NULL,"
        "  status_code INTEGER NOT NULL,"
        "  created_epoch BIGINT NOT NULL,"
        "  PRIMARY KEY (team_id, key))"))
      ;; the reaper's own query: everything past the window, across all teams
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_idem_age ON idempotency_keys (created_epoch)"))))

(define m-0049-login-throttle
  (migration "0049-login-throttle"
    (lambda (conn)
      ;; issue #116: sign-in had no attempt limit and left no record. The record
      ;; is the audit log; this table is only the COUNTER.
      ;;
      ;; A table rather than a query over `audit_log`, which is how QUOTA-3
      ;; dedups its own entries. The difference is the caller: QUOTA-3 asks on a
      ;; scheduler tick, this would have to ask on an UNAUTHENTICATED public
      ;; endpoint, where a `meta LIKE '%"username":"…"%'` scan per request is a
      ;; denial-of-service amplifier an attacker controls. Keyed by username so
      ;; the check is one primary-key lookup.
      ;;
      ;; Epoch columns, not CURRENT_TIMESTAMP: the window is compared in SQL and
      ;; the TEXT format differs by dialect — the trap 0038 through 0048 each name.
      (exec* conn (string-append
        "CREATE TABLE login_throttle ("
        "  username TEXT PRIMARY KEY,"
        "  failures INTEGER NOT NULL DEFAULT 0,"
        "  first_failure_epoch BIGINT,"
        "  last_failure_epoch BIGINT,"
        "  locked_until_epoch BIGINT)")))))

(define m-0050-blob-staging
  (migration "0050-blob-staging"
    (lambda (conn)
      ;; issue #122: a refused upload left its bytes in the store for ever. The
      ;; bytes are written BEFORE admission, deliberately — the size is not known
      ;; until they are, and the alternative is trusting a client-supplied
      ;; Content-Length, which is not enforcement. So the write cannot be avoided;
      ;; what was missing is anything that ever looks at it again.
      ;;
      ;; A TABLE RATHER THAN A SCAN OF THE STORE, because the blob-store seam is
      ;; put/get/delete/stat and has NO list: the issue's "sweep blobs no version
      ;; points at" cannot be written against a bucket at all. This records a
      ;; blob between its write and its version row, so the sweep reads rows
      ;; instead of enumerating objects — bounded by what is in flight, and it
      ;; covers the crash case no refusal handling can.
      ;;
      ;; Epoch, not CURRENT_TIMESTAMP: the age floor is compared in SQL and the
      ;; TEXT format differs by dialect (the trap 0038 onward each name).
      (exec* conn (string-append
        "CREATE TABLE repo_blob_staging ("
        "  org_id TEXT NOT NULL,"
        "  digest TEXT NOT NULL,"
        "  staged_epoch BIGINT NOT NULL,"
        "  PRIMARY KEY (org_id, digest))"))
      ;; the sweep's own query: everything past the floor, across all orgs
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_blob_staging_age ON repo_blob_staging (staged_epoch)"))))

(define m-0051-job-schedules
  (migration "0051-job-schedules"
    (lambda (conn)
      ;; issue #135: the platform had no clock. Nothing ran work on a timer, and
      ;; the workarounds each lose something the job row carries for free — a
      ;; thread started in a plugin's `init!` has no team and no user, so `can?`
      ;; has nobody to answer about and the org gate has no tenant to scope to.
      ;;
      ;; A SCHEDULE IS A ROW THAT ENQUEUES AN ORDINARY JOB. It is not a second
      ;; execution path: the enqueued job inherits the team, the user, quota
      ;; admission, the org gate, cancel, the lease, the fence and the whole
      ;; FLEET surface from `jobs`, exactly as every other job does. So the
      ;; columns here are a PRINCIPAL, a KIND and a CADENCE, and nothing about
      ;; running anything.
      ;;
      ;; `user_id` is NOT NULL deliberately. A schedule with no user would be a
      ;; system principal, and this platform has none (scheduler.rkt's job
      ;; principal is `user-principal`); work that nobody is accountable for is
      ;; work `can?` cannot weigh.
      ;;
      ;; Every clock here is epoch seconds, never the TEXT `created_at`: the due
      ;; test is a SQL comparison and that format differs by dialect — the trap
      ;; migrations 0038 through 0045 each name.
      (exec* conn (string-append
        "CREATE TABLE job_schedules ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  user_id TEXT NOT NULL,"
        "  name TEXT,"
        "  kind TEXT NOT NULL,"
        "  payload TEXT NOT NULL DEFAULT '{}',"
        "  requirements TEXT NOT NULL DEFAULT '{}',"
        "  priority INTEGER NOT NULL DEFAULT 0,"
        "  interval_seconds INTEGER NOT NULL,"
        "  paused INTEGER NOT NULL DEFAULT 0,"
        "  next_run_epoch BIGINT NOT NULL,"
        "  last_run_epoch BIGINT,"
        "  last_job_id TEXT,"
        "  fired INTEGER NOT NULL DEFAULT 0,"
        ;; A skipped tick is RECORDED rather than derived, because nothing
        ;; re-computes it: the moment has passed. A schedule that quietly did
        ;; nothing for a week is this feature's worst failure mode, so the row
        ;; carries the count, the reason and when it last happened.
        "  skipped INTEGER NOT NULL DEFAULT 0,"
        "  last_skip_reason TEXT,"
        "  last_skip_epoch BIGINT,"
        "  created_by TEXT,"
        "  created_epoch BIGINT NOT NULL)"))
      ;; the tick's own query: what is due, cheapest first
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_job_schedules_due ON job_schedules (next_run_epoch)")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_job_schedules_team ON job_schedules (team_id)"))))

(define m-0052-user-timezone
  (migration "0052-user-timezone"
    (lambda (conn)
      ;; issue #137: every date computation in this tree was UTC, so nothing
      ;; could schedule or render anything at an hour a person would recognise.
      ;; `locale` (migration 0018) is the sibling column and this is deliberately
      ;; its shape: nullable, no backfill, and absence means "fall back a layer".
      ;; The org and instance defaults are `instance_settings` documents and need
      ;; no migration, which is what 0023 exists for.
      ;;
      ;; An IANA zone NAME, never a stored offset: an offset is wrong for half
      ;; the year in most of the world, and a schedule is asked about the FUTURE,
      ;; where only the rule can answer.
      (exec* conn "ALTER TABLE users ADD COLUMN timezone TEXT"))))

(define m-0053-schedule-cadence
  (migration "0053-schedule-cadence"
    (lambda (conn)
      ;; #140: an interval cannot say "07:00 on weekdays". 24h from an arbitrary
      ;; create time drifts to whatever minute the row happened to be written,
      ;; which is useless for anything a person reads at the start of their day —
      ;; the case #114 asked for and #135 deliberately did not answer.
      ;;
      ;; NOT CRON, and the reason is a sublanguage rather than a feature: five
      ;; fields with ranges, steps and lists is a parser, and this codebase has
      ;; twice frozen one on purpose (the workflow bindings, the funnel's
      ;; validation vocabulary). A time of day plus a set of weekdays covers both
      ;; waiting callers with no grammar at all.
      ;;
      ;; `timezone` LIVES ON THE SCHEDULE, not resolved from the owner at firing
      ;; time. A schedule is a standing instruction, and if the person who made it
      ;; travels and changes their profile, "07:00 before the morning meeting"
      ;; must not silently move for everybody else. It is DEFAULTED from the
      ;; creator's effective zone (#137) so nobody has to think about it.
      (exec* conn "ALTER TABLE job_schedules ADD COLUMN cadence TEXT NOT NULL DEFAULT 'interval'")
      ;; minutes after LOCAL midnight: one integer, no parsing, and it survives a
      ;; dialect that has no time type
      (exec* conn "ALTER TABLE job_schedules ADD COLUMN at_minute INTEGER")
      ;; a comma-separated subset of 0-6, Sunday = 0, as ISO/POSIX and
      ;; `local-fields` all number it
      (exec* conn "ALTER TABLE job_schedules ADD COLUMN days_of_week TEXT")
      (exec* conn "ALTER TABLE job_schedules ADD COLUMN timezone TEXT"))))
(define m-0054-webhooks
  ;; 0054 and not 0053: #140's `0053-schedule-cadence` is in flight on its own
  ;; branch, and two slices claiming one id would collide in `schema_migrations`
  ;; on whichever instance applied the other first.
  (migration "0054-webhooks"
    (lambda (conn)
      ;; issue #85: an integration had to POLL `GET /api/runs/:id` to learn that
      ;; a run finished. `webhooks:manage` has been in the admin role and in
      ;; `UNREACHABLE-BY-DESIGN` for a year — #113's shape, with the reason
      ;; written down.
      ;;
      ;; The SECRET is sealed (#19's seam, the `webhooks.secret` AAD) and it is a
      ;; CREDENTIAL, not content: it is an HMAC key a receiver verifies with, so
      ;; it belongs in `CREDENTIAL-SECRETS` and is rotated unconditionally by
      ;; `telemachus-secrets rewrap`, unlike the content columns.
      (exec* conn (string-append
        "CREATE TABLE webhooks ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  url TEXT NOT NULL,"
        "  secret TEXT NOT NULL,"
        ;; a comma-separated subset of WEBHOOK-EVENTS; "*" is every event
        "  events TEXT NOT NULL DEFAULT '*',"
        "  description TEXT,"
        "  active INTEGER NOT NULL DEFAULT 1,"
        "  created_by TEXT,"
        "  created_epoch BIGINT NOT NULL)"))
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_webhooks_team ON webhooks (team_id)")
      ;; One row per (event, subscription) — the unit of delivery, of retry and of
      ;; the dead-letter list. The PAYLOAD carries ids, status and timestamps and
      ;; NEVER document content or extracted fields (#85 requirement 2): the
      ;; receiver fetches those under its own credentials, which is also why this
      ;; column needs no sealing while `jobs.payload` does.
      (exec* conn (string-append
        "CREATE TABLE webhook_deliveries ("
        "  id TEXT PRIMARY KEY,"
        "  webhook_id TEXT NOT NULL,"
        "  team_id TEXT NOT NULL,"
        "  event TEXT NOT NULL,"
        "  payload TEXT NOT NULL,"
        ;; pending | delivered | dead
        "  status TEXT NOT NULL DEFAULT 'pending',"
        "  attempts INTEGER NOT NULL DEFAULT 0,"
        "  next_attempt_epoch BIGINT,"
        "  last_status_code INTEGER,"
        "  last_error TEXT,"
        "  last_latency_ms INTEGER,"
        "  created_epoch BIGINT NOT NULL,"
        "  delivered_epoch BIGINT)"))
      ;; the sweep's own query: what is due, oldest first
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_wh_deliveries_due ON webhook_deliveries (status, next_attempt_epoch)")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_wh_deliveries_team ON webhook_deliveries (team_id, created_epoch)"))))

;; issue #60: a worker token expires, and a rotation OVERLAPS so it can expire
;; without an outage. `prev_token_id` is the second slot: a rotation mints a new
;; token, moves the current one here, and the host keeps working on either for
;; the overlap window. Two slots and no more — a keyring would let a leaked
;; credential survive indefinitely behind "but something might still hold it".
;;
;; Nullable, no backfill: a worker token issued before this migration carries a
;; NULL `expires_at`, which `resolve-token` reads as "never", so nothing anybody
;; has deployed stops working. Expiry is opt-in per instance
;; (TELEMACHUS_WORKER_TOKEN_DAYS) — the retention rule's call (DEL-9), where a
;; real default means an upgrade silently starts ending things on a timer.
(define m-0055-worker-token-rotation
  ;; 0055 and not 0054: #85's `0054-webhooks` is in flight on its own branch, and
  ;; two slices claiming one id would collide in `schema_migrations` on whichever
  ;; instance applied the other first.
  (migration "0055-worker-token-rotation"
    (lambda (conn)
      (exec* conn
       "ALTER TABLE executors ADD COLUMN prev_token_id TEXT"
       ;; the claim path resolves a bearer to an executor through EITHER slot
       "CREATE INDEX idx_executors_prev_token ON executors(prev_token_id)"))))

(define m-0056-feeds
  (migration "0056-feeds"
    (lambda (conn)
      ;; issue #114, FEED-2/-5. A feed is CONFIGURATION: where to pull from, whose
      ;; authority the pull spends, and the credential to present. What a pull
      ;; LANDS is slice 4 — this table is deliberately useful before anything
      ;; polls it, because the credential and its rotation are the part that has
      ;; to be right before a byte is fetched.
      ;;
      ;; `user_id` is NOT NULL for the reason 0051's schedules are: there is no
      ;; system principal in this platform. Everything a fetch writes will be that
      ;; person's, judged by their `can?` and billed to their team — which is also
      ;; the complete answer to "who can see a pulled item".
      ;;
      ;; The SECRET is sealed (#19's seam, AAD `feeds.secret:<id>`) and is a
      ;; CREDENTIAL, so it is in `CREDENTIAL-SECRETS` and `rewrap` rotates it
      ;; unconditionally. A sealed column that is not in that registry is
      ;; silently unrotatable, which #83's own notes call the step people forget.
      (exec* conn (string-append
        "CREATE TABLE feeds ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  user_id TEXT NOT NULL,"
        ;; the key prefix a pulled item lands under: feeds/<slug>/<external-id>
        "  slug TEXT NOT NULL,"
        "  name TEXT,"
        ;; one of FEED-KINDS, closed
        "  kind TEXT NOT NULL,"
        "  url TEXT NOT NULL,"
        ;; nullable: a public feed has no credential, and NULL is what
        ;; `rewrap` skips rather than sealing an empty string
        "  secret TEXT,"
        ;; how the secret is presented: none | bearer | header | query
        "  auth TEXT NOT NULL DEFAULT 'none',"
        "  auth_name TEXT,"
        "  active INTEGER NOT NULL DEFAULT 1,"
        "  created_by TEXT,"
        "  created_epoch BIGINT NOT NULL,"
        ;; the last probe or poll: epochs, never TEXT CURRENT_TIMESTAMP, whose
        ;; format differs by dialect (the trap 0038/0039/0041 each name)
        "  last_fetch_epoch BIGINT,"
        "  last_ok_epoch BIGINT,"
        "  last_status INTEGER,"
        ;; FEED-6: host, path and status. Never a query, a header or a body.
        "  last_error TEXT)"))
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_feeds_team ON feeds (team_id)")
      ;; The slug is a KEY PREFIX, so two feeds sharing one in a team would write
      ;; items over each other. Unique per team, as `teams.slug` is per org.
      (exec* conn "CREATE UNIQUE INDEX IF NOT EXISTS idx_feeds_team_slug ON feeds (team_id, slug)"))))

(define m-0057-annotations
  (migration "0057-annotations"
    (lambda (conn)
      ;; issue #65, piece 2. LAY-5's `repo_text.spans` is where a MACHINE says it
      ;; read something; this is where a PERSON says something about a place. The
      ;; two are deliberately separate tables with separate authority: a span is
      ;; provenance an extractor reported and is replaced wholesale when a new
      ;; version supersedes, while an annotation is somebody's own observation and
      ;; survives — including on bytes that are no longer current, where it is
      ;; reported as stale rather than quietly re-pointed at a page it was never
      ;; drawn on.
      ;;
      ;; `version_id` is NOT NULL for that reason: a region with no version is a
      ;; region on unknown bytes, and the one thing an annotation must not do is
      ;; claim to mark a place in a document it has never seen.
      ;;
      ;; The BODY is not sealed, and that follows ENC's line rather than departing
      ;; from it: what the platform retains by itself is sealed, a person's or a
      ;; tool's deliberate product is not. `notes.title` and a review's rationale
      ;; are plaintext for the same reason — an annotation exists only because
      ;; somebody wrote it.
      (exec* conn (string-append
        "CREATE TABLE repo_annotations ("
        "  id TEXT PRIMARY KEY,"
        "  object_id TEXT NOT NULL,"
        "  version_id TEXT NOT NULL,"
        ;; denormalized so a listing and the audit trail do not depend on a join
        ;; to a row an erasure may have removed (AUD-7's rule for `org_id`)
        "  team_id TEXT NOT NULL,"
        "  author_user_id TEXT NOT NULL,"
        ;; one of ANNOTATION-KINDS, closed
        "  kind TEXT NOT NULL,"
        "  body TEXT,"
        ;; the geometry: a page region, a character range, or both. Carried and
        ;; never interpreted — only the renderer knows whether the numbers are
        ;; PDF points or image pixels (LAY-5).
        "  page INTEGER,"
        "  bbox TEXT,"
        "  start_offset INTEGER,"
        "  end_offset INTEGER,"
        ;; optional: the review decision this region was about. The DECISION is
        ;; what LAY-11 hashes; this is a reference to it, not a second chain.
        "  review_id TEXT,"
        "  created_epoch BIGINT NOT NULL,"
        "  updated_epoch BIGINT)"))
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_annotations_object ON repo_annotations (object_id, version_id)")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_annotations_team ON repo_annotations (team_id)")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_annotations_review ON repo_annotations (review_id)"))))

(define m-0058-anchor-receipts
  ;; 0058 and not 0057: #65's `0057-annotations` was in flight on a parallel
  ;; branch while this was written, and two slices claiming one id would collide
  ;; in `schema_migrations` on whichever instance applied the other first — the
  ;; note 0055 carries, for the same reason. It landed first; this stays 0058,
  ;; because an id an instance has already applied is not renumberable.
  (migration "0058-anchor-receipts"
    (lambda (conn)
      ;; issue #66, ANCHOR-3/-9. A receipt is a signed MEASUREMENT of the two
      ;; hash chains at one instant: the review chain's head per team (LAY-11)
      ;; and the audit chain's head per org (AUD-10..16), as one artifact.
      ;;
      ;; THIS TABLE IS NOT THE ANCHOR, and that is worth saying where somebody
      ;; reads the schema. It lives in the same database as the chains it
      ;; measures, so anyone who can rewrite those can delete from here too. It
      ;; exists so the SEQUENCE can be continued across restarts and so an
      ;; operator can fetch what they have not yet retained. The anchor is the
      ;; copy somebody else is holding.
      ;;
      ;; `seq` is instance-wide and strictly increasing, with `prev_hash` naming
      ;; the predecessor's hash: a gap or a reused seq carrying different heads
      ;; is what suppression looks like from the retainer's side, and that is the
      ;; property an export alone does not have.
      (exec* conn
       (string-append
        "CREATE TABLE anchor_receipts ("
        "  id TEXT PRIMARY KEY,"
        "  seq INTEGER NOT NULL,"
        "  prev_hash TEXT,"              ; NULL on the first receipt only
        "  hash TEXT NOT NULL,"          ; sha256 of the signed payload
        "  payload TEXT NOT NULL,"       ; the exact bytes that were signed
        "  signature TEXT NOT NULL,"     ; hex; the algorithm is the payload's version (ANCHOR-16)
        "  public_key TEXT NOT NULL,"    ; hex, so a mismatch is diagnosable
        "  instance_id TEXT NOT NULL,"
        "  emitted_epoch INTEGER NOT NULL,"
        "  chains INTEGER NOT NULL,"     ; how many chain rows the receipt covers
        "  created_by TEXT"              ; NULL when the sweep emitted it
        ")")
       ;; the sequence is the thing that must not fork
       "CREATE UNIQUE INDEX idx_anchor_receipts_seq ON anchor_receipts(seq)"
       "CREATE INDEX idx_anchor_receipts_emitted ON anchor_receipts(emitted_epoch)"))))

(define m-0059-feed-items
  (migration "0059-feed-items"
    (lambda (conn)
      ;; issue #114 slice 4, FEED-16/-18/-19/-21. 0056 made a feed configurable;
      ;; this is what a POLL needs to be idempotent.
      ;;
      ;; FEED-18: the hash is of the payload bytes AS THE ADAPTER COMPOSED THEM,
      ;; not of the source's own `updated_at` — several of the six sources the
      ;; owner named touch that field without changing anything, and `repo-put!`
      ;; on an existing key writes a new VERSION, so believing them would version
      ;; every item on every poll and make both the storage cost and the
      ;; "updated" signal lie.
      ;;
      ;; The row OUTLIVES the document on purpose: deleting a pulled item is an
      ;; ordinary repository delete, and a feed that re-created it on the next
      ;; poll would make that delete undoable only by deleting the feed. So
      ;; `object_id` is nullable, and a row whose object is gone is a tombstone
      ;; the poll honours.
      (exec* conn (string-append
        "CREATE TABLE feed_items ("
        "  id TEXT PRIMARY KEY,"
        "  feed_id TEXT NOT NULL,"
        ;; FEED-16: <owner>-<repo>-<number> for the GitHub adapter, sanitized to
        ;; the key vocabulary — a repository name is somebody else's string.
        "  external_id TEXT NOT NULL,"
        "  content_hash TEXT NOT NULL,"
        "  object_id TEXT,"
        "  version_id TEXT,"
        ;; the source's own notion of when the item last changed, as epoch
        ;; seconds. Epochs, never TEXT CURRENT_TIMESTAMP, whose format differs by
        ;; dialect (the trap 0038/0039/0041 each name).
        "  item_epoch BIGINT,"
        "  first_seen_epoch BIGINT NOT NULL,"
        "  last_seen_epoch BIGINT NOT NULL)"))
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_feed_items_feed ON feed_items (feed_id)")
      ;; one row per item per feed: this is the dedup key, and a second row for
      ;; one item would make an unchanged poll write a version
      (exec* conn "CREATE UNIQUE INDEX IF NOT EXISTS idx_feed_items_ext ON feed_items (feed_id, external_id)")

      ;; FEED-19's cursor and FEED-21's schedule, on the feed itself.
      ;;
      ;; `cursor` is the newest `updated_at` among items that actually LANDED, so
      ;; a write refused by a storage quota cannot be skipped past. `schedule_id`
      ;; is the `job_schedules` row the feed owns; `polling` is DERIVED from it
      ;; and never stored, the rule `missing`/`stale` and executor health live by.
      (exec* conn "ALTER TABLE feeds ADD COLUMN cursor TEXT")
      (exec* conn "ALTER TABLE feeds ADD COLUMN poll_seconds BIGINT")
      (exec* conn "ALTER TABLE feeds ADD COLUMN schedule_id TEXT")
      ;; what the last poll did, so a feed that is running and finding nothing can
      ;; be told from one that is not running
      (exec* conn "ALTER TABLE feeds ADD COLUMN last_items BIGINT"))))


;; issue #87 req 3b (CLS-19…23): a trigger may match on OBJECT METADATA, which is
;; what makes the classification of slices 1 and 2 actionable — "run the invoice
;; pipeline on anything whose doc_type is invoice", rather than on a key prefix
;; somebody has to keep in step with the types by hand.
;;
;; A JSON object of key → value, ALL of which must match, equality only. It is
;; deliberately not a predicate language: a trigger condition is operator-authored
;; and evaluated on the write path, the same reason the funnel's validation
;; vocabulary (`domain/fields/fields.rkt`) and the workflow binding sublanguage
;; are both frozen. The vocabulary is `?attr=`'s, so an operator who can find
;; documents by type can trigger on the same thing in the same words.
(define m-0060-trigger-attrs
  (migration "0060-trigger-attrs"
    (lambda (conn)
      (exec* conn "ALTER TABLE doc_triggers ADD COLUMN match_attrs TEXT NOT NULL DEFAULT '{}'"))))

(define m-0061-redactions
  (migration "0061-redactions"
    (lambda (conn)
      ;; issue #91 requirement 1. A redaction replaces the identifiers in a
      ;; document's text with stable tokens so a model request can be built from
      ;; what is left; this row is the MAP BACK, which requirement 2 will use to
      ;; rehydrate a result.
      ;;
      ;; `token_map` IS THE MOST SENSITIVE COLUMN THIS SCHEMA HAS, and it is
      ;; sealed through `#:credential` — whenever a key exists, never gated on
      ;; `TELEMACHUS_ENCRYPT_CONTENT` (RED-5). The flag is named for credentials
      ;; because #85's signing secret is what earned it (ENC-23), but the property
      ;; it names is "seal whenever a key is configured", and this is the clearest
      ;; case of needing that property which is not a credential: a column holding
      ;; `<PERSON_1> -> Arun Patel` for every person in every redacted document is
      ;; a concordance of exactly the identifiers the step exists to keep out of a
      ;; model request. Under the content switch — whose documented default is OFF
      ;; — the feature would store them in the clear on the ordinary instance, and
      ;; a feature that quietly does the opposite of its name on the default
      ;; configuration is #119's shape.
      ;;
      ;; It is in `CREDENTIAL-SECRETS` for the same reason, and for a second one
      ;; the schedule-payload note already states: a sealed column `rewrap` does
      ;; not walk is silently unrotatable, and here that means every stored map
      ;; stops opening the first time an operator rotates the key — so every
      ;; redacted document becomes permanently un-rehydratable.
      (exec* conn (string-append
        "CREATE TABLE repo_redactions ("
        "  id TEXT PRIMARY KEY,"
        "  object_id TEXT NOT NULL,"
        ;; the version the text was read from: a redaction is about a set of
        ;; bytes, so a new version gets its own row rather than superseding this
        ;; one, and a map is never applied to text it was not made from
        "  version_id TEXT NOT NULL,"
        ;; denormalized, as the annotations table does it, so a listing and the
        ;; audit trail do not depend on a join to a row an erasure may remove
        "  team_id TEXT NOT NULL,"
        "  created_by TEXT NOT NULL,"
        ;; the detector names that RAN, as JSON — requirement 5's report is counts
        ;; per detector, and a count with no list beside it cannot distinguish a
        ;; detector that found nothing from one nobody asked for
        "  detectors TEXT NOT NULL,"
        "  counts TEXT NOT NULL,"
        ;; SEALED. token -> value.
        "  token_map TEXT NOT NULL,"
        ;; the derived `<key>.redacted.txt`, so the row and the document that came
        ;; out of it can find each other
        "  redacted_object_id TEXT,"
        "  created_epoch BIGINT NOT NULL)"))
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_redactions_object ON repo_redactions (object_id, version_id)")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_redactions_team ON repo_redactions (team_id)"))))

(define m-0062-model-requests
  (migration "0062-model-requests"
    (lambda (conn)
      ;; issue #91 requirement 3. There was no model-request log AT ALL — this is
      ;; the first one, not a narrowing of an existing one. `ai.requests` is a
      ;; counter in the quota ledger: it answers how MUCH a team spent and can
      ;; never answer what was sent, where it went, or whose call it was.
      ;;
      ;; THE DEFINING PROPERTY IS WHAT IS NOT HERE: no prompt column, no reply
      ;; column, no excerpt. The digest is the only thing that stands for the
      ;; content, and it is a KEYED mac (RED-18) rather than a bare SHA-256,
      ;; because a bare hash of a short prompt is reversible from a word list and
      ;; would make this table a confirmation oracle over the identifiers
      ;; requirement 1 exists to protect.
      (exec* conn (string-append
        "CREATE TABLE model_requests ("
        "  id TEXT PRIMARY KEY,"
        ;; denormalized, as repo_redactions and the audit log do it: this trail
        ;; outlives the rows it refers to, and a listing must not depend on a
        ;; join to a team an erasure removed
        "  org_id TEXT,"
        "  team_id TEXT,"
        "  user_id TEXT,"
        ;; the named executor, or NULL for the env-configured local model
        "  executor TEXT,"
        ;; push | stream | pull — WHICH path carried the content (RED-16). The
        ;; three leave the process differently and an operator asking \"did this
        ;; text cross the network\" is asking about all three.
        "  transport TEXT NOT NULL,"
        "  model TEXT,"
        ;; the backend's host, never its key and never its query: FEED-6's rule
        "  endpoint TEXT,"
        ;; was this backend off the box? the loopback predicate's answer (RED-21)
        "  hosted INTEGER NOT NULL DEFAULT 0,"
        ;; declared-none | undeclared | local — what the executor said about its
        ;; own content logging, recorded whether or not the requirement is being
        ;; enforced, so the gap is visible rather than assumed (RED-20)
        "  content_logging TEXT NOT NULL,"
        "  prompt_digest TEXT NOT NULL,"
        "  digest_alg TEXT NOT NULL,"
        ;; which key answered. A rotation makes earlier digests incomparable with
        ;; later ones and there is nothing to rewrap, since the prompt was never
        ;; kept — so the discontinuity is RECORDED rather than hidden, and a
        ;; reader sees a new key instead of concluding the text changed.
        "  digest_key_id TEXT,"
        ;; weak shape signals, deliberately kept: a message count and a character
        ;; count are what tell a 40-token question from a whole document
        "  messages INTEGER NOT NULL DEFAULT 0,"
        "  prompt_chars INTEGER NOT NULL DEFAULT 0,"
        "  tokens_used INTEGER,"
        ;; ok | error | refused — the row is what the request WAS, so a failed and
        ;; a refused call are logged too (RED-19). Those are the rows somebody
        ;; auditing a hosted backend came to read.
        "  status TEXT NOT NULL,"
        ;; a short CLOSED label, never an exception message: #83 r4 sealed four
        ;; `error` columns because this platform's own refusals quote what they
        ;; choked on, and the diagnostic already has a sealed home on the job row
        "  error_kind TEXT,"
        "  http_status INTEGER,"
        "  ms INTEGER,"
        "  created_epoch BIGINT NOT NULL)"))
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_model_requests_team ON model_requests (team_id, created_epoch)")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_model_requests_executor ON model_requests (executor)"))))

(define m-0063-model-request-operation
  (migration "0063-model-request-operation"
    (lambda (conn)
      ;; EMB-5 (issue #163). The log could say by which ROUTE content left
      ;; (push / stream / pull) and not WHAT was asked for, because until the
      ;; embedding wire there was only ever one answer. An embedding sends
      ;; document text to a backend exactly as a chat does, so it belongs in this
      ;; table — but `tokens_used` means something different on its row (an INPUT
      ;; count, with no output at all) and an operator reading a mixed log with
      ;; no way to tell them apart would be reading two units in one column.
      ;;
      ;; Overloading `transport` with a fourth value was the cheaper option and
      ;; is wrong: push/stream/pull answer "by what route", which is a different
      ;; question, and `stream` is already a push. Two questions, two columns.
      ;;
      ;; NULLABLE, with no backfill: every row written before this migration was
      ;; a chat, and `COALESCE(operation,'chat')` says so at every read. A
      ;; backfilled column would claim the rows had been classified when nothing
      ;; had classified them — migration 0045's lesson, where COALESCE(epoch,0)
      ;; read an un-backfilled row as infinitely old.
      (exec* conn "ALTER TABLE model_requests ADD COLUMN operation TEXT"))))



;; 0064 — THE FIRST BINARY COLUMN IN THIS SCHEMA (#189 step 4, VEC-18…24).
;;
;; One row per chunk of one VERSION of one document, holding that chunk's
;; embedding as packed little-endian float32 (`domain/ai/vectors.rkt`), sealed as
;; BYTES under the content switch. Zero `BLOB`/`BYTEA` columns existed before
;; this one, which is why the spelling is branched rather than assumed: SQLite
;; says `BLOB` and PostgreSQL says `BYTEA`, and a `BLOB` column declared on
;; PostgreSQL is a syntax error at migration time — loud, and therefore the
;; harmless half. The half that would NOT have been loud is the round trip, so it
;; was measured before this was written: all 256 byte values survive
;; `db-kit/portable` unchanged on both dialects.
;;
;; VEC-18 — THE KEY IS THE VERSION, exactly as `repo_text`'s is. A vector is of
;; a chunk of the text of a particular set of bytes, so a new upload does not
;; "update" it, it replaces the set wholesale — the rule `repo_text.spans`
;; already lives by (LAY-5), and the reason a superseded version's vectors can
;; never score in a search: step 5's scan joins `o.current_version_id`.
;;
;; VEC-19 — `id` IS SYNTHETIC AND THE NATURAL KEY IS A UNIQUE INDEX, which is
;; not tidiness. The AAD of a sealed column is `<table>.<column>:<row-id>`
;; (ENC's rule), and `telemachus-secrets rewrap` walks a column by ONE id
;; column — so a composite primary key here would have meant teaching the
;; rotation CLI about composite keys to satisfy VEC-3. A uuid costs 36 bytes and
;; leaves both the AAD rule and the CLI as they are. The natural key is still
;; enforced, as an index, because "one vector per chunk per version" is the
;; property the write path depends on.
;;
;; VEC-20 — `model` IS A COLUMN BECAUSE A MODEL CHANGE INVALIDATES EVERYTHING
;; (EMB-8). Vectors from two checkpoints are not comparable and mixing them does
;; not raise — it answers confidently and wrongly — so the read filters on it in
;; SQL rather than discarding mismatches mid-scan. `dims` is deliberately NOT a
;; column: VEC-15 reads the width off the bytes, and a stored copy of a fact the
;; bytes already carry is LIVE-IN's shape, able to disagree with them.
(define m-0064-chunk-vectors
  (migration "0064-chunk-vectors"
    (lambda (conn)
      (define blob (case (db-dialect conn) [(postgresql) "BYTEA"] [else "BLOB"]))
      (exec* conn
       (string-append
        "CREATE TABLE repo_chunks ("
        "  id TEXT PRIMARY KEY,"
        "  object_id TEXT NOT NULL,"
        "  version_id TEXT NOT NULL,"
        "  idx INTEGER NOT NULL,"          ; the chunk's position in the document
        "  start_off INTEGER NOT NULL,"    ; CHUNK-1: character offsets into
        "  end_off INTEGER NOT NULL,"      ;   repo_text.content, = spans' coordinates
        "  model TEXT NOT NULL,"
        "  vector " blob " NOT NULL,"
        "  created_epoch INTEGER NOT NULL)")
       ;; VEC-19's natural key, enforced
       "CREATE UNIQUE INDEX repo_chunks_chunk ON repo_chunks(object_id, version_id, idx)"
       ;; the delete path and the write path both act per object
       "CREATE INDEX repo_chunks_object ON repo_chunks(object_id)"))))

(define m-0065-help-corpus
  (migration "0065-help-corpus"
    (lambda (conn)
      ;; HELP‑3 — THE CORPUS IS THE INSTANCE'S, NOT A TEAM'S, so there is no
      ;; `team_id` here and no `can?` on the read. These are the product's own
      ;; shipped documents: the same bytes on every install, already published on
      ;; GitHub and on the project's own Pages site. Putting them in
      ;; `repo_objects` instead would have charged somebody's storage quota for
      ;; the platform's manual, listed them in that team's documents and search,
      ;; offered them to its knowledge-graph extraction — and, since
      ;; `repo_objects.team_id` is NOT NULL, done all of that once per team.
      ;;
      ;; HELP‑4 — THE IDENTITY IS THE PATH AND THE STALENESS TEST IS A HASH OF
      ;; THE FILE. A repository document is versioned because somebody uploads a
      ;; new one; a documentation file simply differs from the one that was
      ;; ingested last time, which is the rule `locales/ja.json` and the
      ;; screenshot caption catalogs already live by (`source-hash`). So
      ;; re-ingesting an unchanged tree costs nothing and no model request.
      (define blob (case (db-dialect conn) [(postgresql) "BYTEA"] [else "BLOB"]))
      (exec* conn
       (string-append
        "CREATE TABLE help_docs ("
        "  id TEXT PRIMARY KEY,"
        "  path TEXT NOT NULL,"            ; the source path, as given to the ingest
        "  locale TEXT NOT NULL,"
        "  title TEXT NOT NULL,"
        "  content TEXT NOT NULL,"
        "  source_hash TEXT NOT NULL,"     ; sha1 of the file's text — HELP‑4
        "  chunk_count INTEGER NOT NULL,"
        "  bytes INTEGER NOT NULL,"
        "  updated_epoch INTEGER NOT NULL)")
       "CREATE UNIQUE INDEX help_docs_path ON help_docs(path)"
       "CREATE INDEX help_docs_locale ON help_docs(locale)"
       ;; HELP‑5 — `vector` IS NOT SEALED, AND THAT IS THE ONE PLACE THIS SCHEMA
       ;; DELIBERATELY DIVERGES FROM `repo_chunks`. VEC‑3 seals that column
       ;; because embedding inversion recovers much of a chunk's source text and
       ;; the source is a team's own document, so an unsealed vector beside a
       ;; sealed `repo_text` would undo #83 on the instance that asked for it.
       ;; Here the source text is the product's published documentation: an
       ;; inversion that recovered it perfectly would recover a web page. Sealing
       ;; it would protect nothing, and would add a column
       ;; `telemachus-secrets rewrap` must walk — which is how a sealed value
       ;; becomes silently unrotatable.
       (string-append
        "CREATE TABLE help_chunks ("
        "  id TEXT PRIMARY KEY,"
        "  doc_id TEXT NOT NULL,"
        "  idx INTEGER NOT NULL,"
        "  start_off INTEGER NOT NULL,"    ; CHUNK‑1's coordinates, into help_docs.content
        "  end_off INTEGER NOT NULL,"
        "  heading TEXT NOT NULL,"         ; HELP‑6: the Markdown heading above the chunk
        "  model TEXT NOT NULL,"
        "  vector " blob " NOT NULL,"
        "  created_epoch INTEGER NOT NULL)")
       "CREATE UNIQUE INDEX help_chunks_chunk ON help_chunks(doc_id, idx)"
       "CREATE INDEX help_chunks_doc ON help_chunks(doc_id)"))))

(define m-0066-job-finished-age
  (migration "0066-job-finished-age"
    (lambda (conn)
      ;; QVIZ-1 — WHEN DID THIS JOB FINISH? (issue #184.) Arrivals and claims
      ;; are already derivable — `created_epoch` (0041) and `started_epoch`
      ;; (0038) — so the flow picture was one column short of being a query over
      ;; rows that already exist, with no counter table and therefore no
      ;; retention decision to make.
      ;;
      ;; It needs a column for the reason the four migrations above it each name
      ;; in their own comment: `jobs.finished_at` is TEXT CURRENT_TIMESTAMP,
      ;; whose format differs by dialect (SQLite `2026-10-29 04:16:09`,
      ;; PostgreSQL `...225696-07`), so bucketing on it is wrong on one engine
      ;; and invisible on the other. Fifth instance of that shape.
      ;;
      ;; Nothing backfills it. A job that finished before this migration reports
      ;; no completion minute rather than one derived from nothing — DEL-9's
      ;; rule, where an unknown age means never stale and never infinitely old.
      (exec* conn "ALTER TABLE jobs ADD COLUMN finished_epoch BIGINT"))))

(define m-0067-model-request-job
  (migration "0067-model-request-job"
    (lambda (conn)
      ;; OBSV: the log answered "what left this process" and not "what it was for". A row
      ;; for a pull call is written by the route that enqueued the job, so the route's own
      ;; `ms` covers the queue wait as well as the call, it cannot know the tokens the model
      ;; produced, and nothing joined the row to the job it served. `job_id` is that join.
      ;;
      ;; NULLABLE, no backfill: rows written before this are honest rows with no job to
      ;; name, and a backfill would have to guess — the same reason 0063 left `operation`
      ;; null rather than claiming an unclassified row was a chat.
      (exec* conn "ALTER TABLE model_requests ADD COLUMN job_id TEXT")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_model_requests_job ON model_requests (job_id)"))))

(define m-0068-note-tags
  (migration "0068-note-tags"
    (lambda (conn)
      ;; TAG-1 — TAGS ON A NOTE (issue #245). A tag is a ROW BINDING a word to a
      ;; note. There is deliberately no table saying which tags EXIST: the team's
      ;; tag list is DERIVED from the tags in use (SELECT DISTINCT), which is
      ;; #239's PATH-1 decided for the other table and the same rule `available`
      ;; locales live by. So a tag cannot be empty, and it stops existing when
      ;; its last note drops it.
      ;;
      ;; TAG-2 — A JOIN TABLE, NOT A DELIMITED COLUMN ON `notes`. The feed
      ;; queue's `,racket,ops,` with a LIKE (QUEUE-6) is the other precedent in
      ;; this tree, and it earned that shape by needing to ORDER and compare on
      ;; the row's own columns. The two things #245 implies are "list this team's
      ;; tags" and "filter notes by tag", and a delimited column answers the
      ;; first with a full scan plus a split in Racket, and the second with
      ;; `LIKE '%,x,%'` — a LEADING wildcard, which PERF-5 measured as unable to
      ;; use its index at all (a key search costs as much as a content search at
      ;; 20,000 rows for exactly that reason).
      ;;
      ;; `team_id` is denormalized onto the row so the derived list and the
      ;; filter are one indexed read rather than a join back to `notes` — the
      ;; move `audit_log.org_id` already makes, and for the same reason: the
      ;; listing must not depend on a join to a row that may be gone.
      ;;
      ;; The PRIMARY KEY is what makes a tag idempotent per note: tagging twice
      ;; is one row, so the write path needs no "already there?" read.
      (exec* conn
       (string-append
        "CREATE TABLE note_tags ("
        "  note_id TEXT NOT NULL,"
        "  team_id TEXT NOT NULL,"
        "  tag TEXT NOT NULL,"                  ; normalized: trimmed, collapsed, lower-cased
        "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
        "  PRIMARY KEY (note_id, tag))")
       "CREATE INDEX idx_note_tags_team_tag ON note_tags(team_id, tag)"
       "CREATE INDEX idx_note_tags_note ON note_tags(note_id)"))))

;; issue: email delivery and notifications. 0069 and not 0068: #245's
;; `0068-note-tags` is in flight on its own branch, and two slices claiming one
;; id collide in `schema_migrations` on whichever instance applied the other
;; first — the collision 0054 records, for the third time. A GAP is harmless:
;; `all-migrations` is an ordered list of names, not a contiguous sequence.
(define m-0069-email
  (migration "0069-email"
    (lambda (conn)
      ;; ---- the address somebody can actually be reached at (MAIL-4, MAIL-5) --
      ;;
      ;; `users.email` HAS EXISTED SINCE MIGRATION 0001 AND NOTHING IN THE TREE
      ;; HAS EVER WRITTEN TO IT. `create-user!` does not take an address,
      ;; `POST /api/profile` takes `locale` and `timezone`, `POST /api/members`
      ;; takes a username, and `provision!` uses the address as the USERNAME and
      ;; leaves this column NULL. So it is NULL on every row of every instance:
      ;; #113's shape, a field declared and published in the schema and filled by
      ;; nothing. A notification subsystem keyed on it would have sent nothing to
      ;; nobody for ever, and the only symptom would have been silence.
      ;;
      ;; `users.email` NOW HOLDS A VERIFIED ADDRESS AND NOTHING ELSE, and the
      ;; alternative was considered and rejected. Keeping the CLAIMED address
      ;; there with this epoch as a flag is one place to read instead of two —
      ;; and it makes `users.email` a column whose trustworthiness a reader has to
      ;; know about, which is PULL-11e's rule: a field a reader learns to distrust
      ;; is worse than no field, and every future consumer of it (a report, a
      ;; console card, somebody's plugin) would have to remember the flag.
      ;;
      ;; So a PENDING address lives in `email_verifications.address` below and
      ;; arrives here only once it has answered (MAIL-5). The failure that
      ;; protects against is specific and silent: one transposed character and a
      ;; colleague's notifications go to a stranger indefinitely, while the person
      ;; who typed it concludes notifications are broken.
      ;;
      ;; This epoch records WHEN, which is what a profile card and an operator
      ;; both want to see; it is also the cheap SQL filter in the notification
      ;; fan-out, where it is belt-and-braces rather than the authority.
      (exec* conn "ALTER TABLE users ADD COLUMN email_verified_epoch BIGINT")

      ;; One outstanding verification per user, so the row is keyed by the user
      ;; and a re-request REPLACES it — an older link stops working, which is the
      ;; behaviour somebody who clicked "send it again" expects.
      ;;
      ;; THE TOKEN IS HASHED THROUGH `hash-token`, THE ONE TOKEN-HASHING RULE.
      ;; SEC-3 found `activation_tokens` still on a pre-#13 bare SHA-1 over a
      ;; compiled-in salt in a clean-MIT tree published on GitHub, and the finding
      ;; was not the digest's strength — it was that there were TWO rules and the
      ;; weaker one was the one nobody looked at. `address` is THE PENDING
      ;; ADDRESS, and it lives here rather than in `users.email` for the reason
      ;; above — so this row is the whole of "what am I waiting on", and a link
      ;; that arrives after somebody changed their mind confirms the address it
      ;; was issued for or nothing at all.
      (exec* conn (string-append
        "CREATE TABLE email_verifications ("
        "  user_id TEXT PRIMARY KEY,"
        "  address TEXT NOT NULL,"
        "  token_hash TEXT NOT NULL,"
        "  expires_epoch BIGINT NOT NULL,"
        "  created_epoch BIGINT NOT NULL)"))
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_email_verif_hash ON email_verifications (token_hash)")

      ;; ---- the transport (MAIL-2, MAIL-3) -----------------------------------
      ;;
      ;; ONE ROW, and `id` is pinned to the literal 'default' so there can only
      ;; ever be one: the `From` address is the INSTANCE's own identity, and a
      ;; second row would be a second identity with no rule saying which answers.
      ;;
      ;; A TEAM CONFIGURES NOTHING HERE. A team-chosen SMTP host is an SSRF
      ;; primitive, and a team able to set `from_address` could send mail as the
      ;; instance. `instance:manage`, and no `team_id` column to tempt anybody.
      ;;
      ;; THE PASSWORD IS SEALED — `#:credential`, so it seals whenever a key is
      ;; configured rather than waiting for the content switch (ENC-23's live
      ;; defect) — and it is in `CREDENTIAL-SECRETS` in `cli/telemachus-secrets.rkt`
      ;; IN THE SAME COMMIT AS THIS TABLE. VEC-19's rule, and here the cost of
      ;; forgetting is specific: a sealed column `rewrap` does not walk is
      ;; silently unrotatable, so every notification on the instance would stop
      ;; for ever at the first key rotation, with the transport still reporting
      ;; itself configured.
      ;;
      ;; Matrix put its credential in the ENVIRONMENT (MTX-3) because a plugin
      ;; cannot own a sealed column (FEED-5) and had no other choice. This is
      ;; core, and the requirement is that an ADMIN configures it — so it is a
      ;; row: no restart, and no shell on the box.
      (exec* conn (string-append
        "CREATE TABLE email_transport ("
        "  id TEXT PRIMARY KEY,"
        "  host TEXT NOT NULL,"
        "  port INTEGER NOT NULL,"
        ;; none | starttls | tls — `net/smtp` takes the first two through
        ;; `#:tls-encode` and the third through `#:tcp-connect`, so the mode is
        ;; stored rather than guessed from the port: 587 with implicit TLS and
        ;; 465 with STARTTLS both exist in the wild.
        "  security TEXT NOT NULL DEFAULT 'starttls',"
        "  username TEXT,"
        "  password TEXT,"
        ;; what a reader sees in their client, and what a bounce comes back to
        "  from_address TEXT NOT NULL,"
        "  from_name TEXT,"
        ;; the console's own base URL, because a notification's whole usefulness
        ;; is the link back and this process cannot know what hostname somebody
        ;; reached it on — the Host header is the CALLER's, and a notification is
        ;; composed by a sweep with no request in sight.
        "  base_url TEXT,"
        "  active INTEGER NOT NULL DEFAULT 1,"
        ;; the probe's record (MAIL-12), so an operator can see that the last test
        ;; worked without sending another
        "  last_test_epoch BIGINT,"
        "  last_test_ok INTEGER,"
        "  last_test_error TEXT,"
        "  updated_by TEXT,"
        "  updated_epoch BIGINT NOT NULL)"))

      ;; ---- the queue (MAIL-7) ------------------------------------------------
      ;;
      ;; Webhooks' table with the URL swapped for a recipient, and the shape is
      ;; taken deliberately rather than by habit: claim-before-send (WHK-1),
      ;; `attempts` compared as well as set so two senders cannot both win a row,
      ;; and the due time moved out BEFORE the send so a sender that dies leaves a
      ;; row that becomes due again on its own backoff with nothing to reap
      ;; (WHK-2).
      ;;
      ;; EMAIL NEEDS THIS MORE THAN A WEBHOOK DOES. An SMTP server is routinely
      ;; unavailable for minutes, so the retry curve is load-bearing rather than
      ;; belt-and-braces; and a duplicate send is not an idempotent POST a
      ;; receiver can dedupe on a delivery id, it is the same message in a
      ;; person's inbox twice.
      ;;
      ;; `subject` and `body` are COMPOSED, not content (MAIL-9): ids, a status,
      ;; a workflow slug and a link. That is what lets this column go unsealed
      ;; where `jobs.payload` does not — the same argument `webhook_deliveries.payload`
      ;; makes, and it binds harder here, because the destination is an inbox on
      ;; somebody else's server.
      (exec* conn (string-append
        "CREATE TABLE email_deliveries ("
        "  id TEXT PRIMARY KEY,"
        ;; nullable: a verification message and a transport test belong to no team
        "  team_id TEXT,"
        ;; who it is for. The ADDRESS is copied onto the row rather than joined at
        ;; send time, because a person who changes their address mid-queue must
        ;; not have a pending notification redirected to the new one — it was
        ;; composed for a reader at the address they held when it was queued.
        "  user_id TEXT,"
        "  recipient TEXT NOT NULL,"
        ;; the notification category, or `verify` / `test` for the two
        ;; transactional messages. A closed vocabulary, checked by the writer.
        "  category TEXT NOT NULL,"
        ;; the EVENTS member this came from, absent for the transactional two
        "  event TEXT,"
        "  subject TEXT NOT NULL,"
        "  body TEXT NOT NULL,"
        ;; pending | sent | dead
        "  status TEXT NOT NULL DEFAULT 'pending',"
        "  attempts INTEGER NOT NULL DEFAULT 0,"
        "  next_attempt_epoch BIGINT,"
        "  last_error TEXT,"
        "  last_latency_ms INTEGER,"
        "  created_epoch BIGINT NOT NULL,"
        "  sent_epoch BIGINT)"))
      ;; the sweep's own query: what is due, oldest first
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_email_due ON email_deliveries (status, next_attempt_epoch)")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_email_team ON email_deliveries (team_id, created_epoch)")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_email_user ON email_deliveries (user_id, created_epoch)")

      ;; ---- a person's own answer (MAIL-15, MAIL-16) --------------------------
      ;;
      ;; ONLY THE EXPLICIT CHOICE IS STORED, and `enabled` is therefore only ever
      ;; 0: at this layer absence means "I have not objected", so a stored `true`
      ;; and no row at all would be the same state written two ways —
      ;; `feature_settings`' rule, and the distinction session policy spells out
      ;; with an explicit null where it really does have three states.
      ;;
      ;; NOT KEYED BY TEAM, and that is a stated limit rather than an oversight.
      ;; An event is emitted FOR a team, so "workflow mail from this team but not
      ;; that one" is a real want — and it is a refinement: a person is in one org
      ;; and several teams, so a per-team preference makes "do I get these"
      ;; depend on which team a run was in, which doubles the surface and the
      ;; console card for a want nobody has stated yet. The resolution reports
      ;; WHICH layer answered, so a team layer is additive.
      (exec* conn (string-append
        "CREATE TABLE email_prefs ("
        "  user_id TEXT NOT NULL,"
        "  category TEXT NOT NULL,"
        "  enabled INTEGER NOT NULL DEFAULT 1,"
        "  updated_epoch BIGINT NOT NULL,"
        "  PRIMARY KEY (user_id, category))")))))

;; 0070 — what a mailed token is FOR (RESET-1).
;;
;; `activation_tokens` has held one kind of token since 0006: an invitation, for
;; a person who has never had a password. A reset is the same mechanism pointed
;; at somebody who already has one, and sharing the column without saying which
;; is which would be wrong twice over.
;;
;; THE FIRST REASON IS THE SLOT. `mint-activation!` invalidates a user's prior
;; unused token, which is the right rule for one outstanding link per person and
;; the wrong one for two kinds at once: asking for a reset would silently retire
;; a pending invitation, and accepting an invitation would retire a reset link
;; the same person had just asked for. One slot per purpose is one line here and
;; cannot be got wrong later.
;;
;; THE SECOND IS WHAT REDEEMING ONE DOES. Activation sets `users.status` to
;; 'active' — which is how an invited person becomes real, and is also, on an
;; account somebody SUSPENDED, a privilege restoration reachable from the
;; mailbox. A reset deliberately touches neither `users.status` nor
;; `provisioning`, so the two redemptions are different writes and a token must
;; name which one it authorizes rather than being accepted by both.
;;
;; The backfill is not a guess: every row that exists predates the reset flow.
(define m-0070-token-purpose
  (migration "0070-token-purpose"
    (lambda (conn)
      (exec* conn
       "ALTER TABLE activation_tokens ADD COLUMN purpose TEXT"
       "UPDATE activation_tokens SET purpose = 'activate' WHERE purpose IS NULL"
       "CREATE INDEX idx_activation_purpose ON activation_tokens(user_id, purpose)"))))

(define m-0072-mail-verify-tls
  (migration "0072-mail-verify-tls"
    (lambda (conn)
      ;; MAIL-26 — WHETHER THE RELAY'S CERTIFICATE IS VERIFIED, AND THE DEFAULT
      ;; IS WHAT THE TRANSPORT ALREADY DID. `transport.rkt`'s own header has
      ;; stated since the MAIL slice that the TLS branches do NOT verify:
      ;; `net/smtp` passes no `#:context`, so the default client context answers
      ;; and that one accepts a self-signed certificate. So TLS here has
      ;; defended against a PASSIVE listener on the path and never against an
      ;; active machine-in-the-middle, which can present any certificate it
      ;; likes.
      ;;
      ;; It is a COLUMN and not an environment variable for the reason the
      ;; credential beside it is a column (MAIL-3): the requirement is that an
      ;; ADMIN configures the transport over HTTP, with no restart and no shell
      ;; on the box. There is exactly one transport row, so a column here is
      ;; instance-wide anyway.
      ;;
      ;; DEFAULT 0, which is this tree's standing rule rather than a preference:
      ;; an upgrade must change nothing anybody has deployed (ENVN-1, DEL-9,
      ;; PULL-15a), and verification would refuse the self-signed internal relay
      ;; these deployments often run — so flipping it silently would stop a
      ;; working instance's mail with a message about a certificate. RED-20's
      ;; shape: the gap is REPORTED rather than assumed, because `verify_tls` is
      ;; on every read.
      (exec* conn
       "ALTER TABLE email_transport ADD COLUMN verify_tls INTEGER NOT NULL DEFAULT 0"))))

(define m-0071-research-sources
  (migration "0071-research-sources"
    (lambda (conn)
      ;; RG-1 — A BOOKMARK IS A REPOSITORY DOCUMENT, AND A TYPED ROW HOLDS THE
      ;; URL (issue #191 slice 1). The BYTES go to the repository under
      ;; `research/<host>/<slug>-<id8>`, which buys visibility, grants and
      ;; sharing, keyword search over extracted text, `?semantic=1`, retention,
      ;; the cascade delete, "Processed by", `storage.bytes`, the read audit and
      ;; the put-hook trigger seam — every one of them with no new code, which
      ;; is the call FEED-1 made for a pulled item and `0022-fold-documents`
      ;; settled in general.
      ;;
      ;; The URL needs a ROW for QUEUE-1's reason: "have we already got this",
      ;; "which are stale", "did it change" and "did the last fetch fail" are SQL
      ;; questions over a unique index and an epoch, and a LAY-4 attribute is a
      ;; string compared for equality. It is the feed row's shape — a typed row
      ;; for the thing watched, repository objects for what came back — with ONE
      ;; deliberate difference: there is NO CREDENTIAL COLUMN. A feed has one
      ;; because an operator configures it against an API; a bookmark is a public
      ;; page a member was reading, and a sealed credential on a member-writable
      ;; row would borrow FEED-5's machinery into a surface where its trust
      ;; argument does not hold (RG-3).
      ;;
      ;; `user_id` is NOT NULL for 0051's and 0056's reason: there is no system
      ;; principal here. Every fetch is somebody's, judged by their `can?` and
      ;; billed to their team — which is also the whole answer to "who can see
      ;; what this archived".
      (exec* conn (string-append
        "CREATE TABLE research_sources ("
        "  id TEXT PRIMARY KEY,"
        "  team_id TEXT NOT NULL,"
        "  user_id TEXT NOT NULL,"
        ;; AS GIVEN, so the person can see what they pasted…
        "  url TEXT NOT NULL,"
        ;; …and the CANONICAL form is the identity. RG-1: lower-case the scheme
        ;; and host, drop a default port, drop the fragment, and NOTHING ELSE.
        "  url_canon TEXT NOT NULL,"
        "  title TEXT,"
        "  note TEXT,"
        ;; RG-2 — THE KEY IS COMPUTED ONCE AND REUSED FOR EVERY LATER FETCH, and
        ;; that is the whole of the permanence story: a re-fetch is a new VERSION
        ;; of the same key, so the old bytes stay addressable and "what did this
        ;; page say when I bookmarked it" is a version read. A new object per
        ;; fetch would be N documents nobody can diff and N search hits for one
        ;; page. It is stored rather than recomputed because the extension comes
        ;; from the content type the first fetch was SERVED, and a page that
        ;; later answers as a PDF must not start a second key.
        "  object_key TEXT,"
        "  object_id TEXT,"
        "  active INTEGER NOT NULL DEFAULT 1,"
        "  created_by TEXT,"
        ;; epochs throughout, never TEXT CURRENT_TIMESTAMP, whose format differs
        ;; by dialect — the trap 0038/0039/0041/0066 each name.
        "  created_epoch BIGINT NOT NULL,"
        "  fetched_epoch BIGINT,"
        "  last_ok_epoch BIGINT,"
        "  last_status INTEGER,"
        ;; SEALED (RG-3), `#:forgiving`, under the CONTENT switch. #83 r4 sealed
        ;; four `error` columns because this platform's own code quotes what it
        ;; choked on; a fetch failure is somebody else's server's words about a
        ;; URL a member chose. `safe-url` has already dropped the query on the
        ;; way into the exception, and the seal is what covers the rest.
        "  last_error TEXT,"
        ;; what the last fetch was: the three questions "did it change?" needs
        "  content_type TEXT,"
        "  content_sha256 TEXT,"
        "  content_bytes BIGINT,"
        ;; the conditional-request headers, stored as served so a re-fetch can
        ;; offer them. Not used in slice 1 — RG-12's scheduled re-fetch is what
        ;; wants them — and here because they arrive with the fetch that is
        ;; already happening, and a column added later cannot backfill them.
        "  etag TEXT,"
        "  last_modified TEXT,"
        "  fetches INTEGER NOT NULL DEFAULT 0)"))
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_research_team ON research_sources (team_id)")
      ;; "Have we already bookmarked this?" — and it is per TEAM, because the
      ;; archive is the team's. Two teams bookmarking one page get two rows and
      ;; two archives, which is the same answer DOC-5's org-scoped blob dedup
      ;; gives: the BYTES are shared, the documents are not.
      (exec* conn (string-append "CREATE UNIQUE INDEX IF NOT EXISTS idx_research_team_url "
                                 "ON research_sources (team_id, url_canon)"))
      ;; "Which are stale?" is `ORDER BY fetched_epoch ASC`, and slice 2's
      ;; `research_list_stale` is the reader.
      (exec* conn (string-append "CREATE INDEX IF NOT EXISTS idx_research_stale "
                                 "ON research_sources (team_id, fetched_epoch)")))))

(define m-0073-note-format
  (migration "0073-note-format"
    (lambda (conn)
      ;; ORG-1 — THE FORMAT IS A DECLARED PROPERTY OF THE NOTE, AND MARKDOWN
      ;; STAYS THE DEFAULT. #246 asks for org-mode notes; what it does not ask
      ;; for, and what this column is the alternative to, is AUTO-DETECTION —
      ;; which is the tempting version and is wrong on its first line. A body
      ;; beginning `* something` is a valid Markdown bullet AND a valid org
      ;; headline, and the two render completely differently, so a detector
      ;; would silently change what somebody's note looks like, and change it
      ;; again the next time they edited that line.
      ;;
      ;; DEFAULT 'markdown', which is this tree's standing rule rather than a
      ;; preference (ENVN-1, DEL-9, PULL-15a, MAIL-26): every note that exists
      ;; is Markdown and `mdRender` is the only renderer the e2e gate's §3c
      ;; sanitiser case covers, so an upgrade must leave every existing note
      ;; rendering exactly as it did.
      ;;
      ;; A COLUMN AND NOT A `note_formats` TABLE, because the vocabulary is
      ;; closed and lives in `notes.rkt` (`NOTE-FORMATS`): a row per format
      ;; would be a second copy of a decision the code already makes, free to
      ;; disagree with it — `polling`'s and `archived`'s rule (RG-23).
      (exec* conn
       "ALTER TABLE notes ADD COLUMN format TEXT NOT NULL DEFAULT 'markdown'"))))

(define m-0074-note-links
  (migration "0074-note-links"
    (lambda (conn)
      ;; ORG-7 — THE EDGES ARE EXTRACTED ON WRITE RATHER THAN PARSED ON READ.
      ;; #247 needs an edge set it can query and authorize per row, and parsing
      ;; every note's body on every graph read is a `LIKE '%[[%'` with a LEADING
      ;; wildcard — which PERF-5 measured as unable to use its index at all.
      ;; TAG-2's argument for a join table over a delimited column, at a second
      ;; asker.
      ;;
      ;; 🔑 THERE IS NO `dst_note_id` COLUMN, AND ORG-8 NAMED ONE. The decision
      ;; it states is kept exactly — a link to a note that does not exist is
      ;; stored as broken, with its raw target, and reported — but the column is
      ;; not what keeps it, because a stored resolution is a copy of a decision
      ;; that the NOTES change under it:
      ;;
      ;;   * somebody deletes the target and every stored id pointing at it is
      ;;     a lie until something nulls it;
      ;;   * and the one that decided it — somebody writes `[[Levee 7 survey]]`
      ;;     BEFORE creating that note, which is exactly how org-roam is used,
      ;;     and a stored NULL never heals. The link would stay broken for ever
      ;;     while the note it names sat in the same team.
      ;;
      ;; Healing it would mean re-resolving on create, on rename and on delete —
      ;; three statements and an invariant to keep — which is the shape RG-23,
      ;; TAG-1, PATH-1 and the Localization Manager's `missing`/`stale` all
      ;; refuse. So what is stored is the TARGET AS WRITTEN plus its fold, both
      ;; written once in the same INSERT and never updated, and `dst` is resolved
      ;; by an indexed equality at read time. ORG-7's objection is satisfied in
      ;; full: the expensive half (parsing a body) happens on write, and the
      ;; cheap half (matching a target) is a lookup.
      ;;
      ;; `target_fold` is therefore NOT the drift shape even though it duplicates
      ;; information: it is a pure function of `raw_target`, written beside it,
      ;; and neither is ever rewritten — so they cannot come apart. What could
      ;; come apart is a resolution, and that is the one thing not stored.
      (exec* conn
       (string-append
        "CREATE TABLE note_links ("
        "  id TEXT PRIMARY KEY,"
        "  src_note_id TEXT NOT NULL,"
        "  team_id TEXT NOT NULL,"
        ;; the target AS WRITTEN, so ORG-8 can show a reader the link that does
        ;; not work rather than the empty space where one used to be
        "  raw_target TEXT NOT NULL,"
        ;; what actually matches: case-folded and whitespace-collapsed by
        ;; `fold-key`, in Racket rather than with SQL's `lower()`, because the
        ;; two dialects do not fold non-ASCII the same way and this console
        ;; ships `ja`
        "  target_fold TEXT NOT NULL,"
        "  label TEXT NOT NULL DEFAULT '',"
        ;; the order they appear in the body, so "the links in this note" has a
        ;; deterministic answer rather than the engine's
        "  ord INTEGER NOT NULL DEFAULT 0)"))
      ;; "what does this note link to" — the outgoing read
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_note_links_src ON note_links (src_note_id)")
      ;; ORG-15 — "what links here", which is `note_links` read in REVERSE and is
      ;; the half people actually use. Keyed on the team as well as the fold
      ;; because `notes.id` is instance-global (ORG-10) and a backlink must never
      ;; cross a team.
      (exec* conn (string-append "CREATE INDEX IF NOT EXISTS idx_note_links_target "
                                 "ON note_links (team_id, target_fold)"))
      ;; ONE ROW PER DISTINCT TARGET PER NOTE. An edge is a relation between two
      ;; notes and two mentions of it are one relation; this is also what bounds
      ;; a note's row count by its distinct targets rather than by how often
      ;; somebody repeated themselves.
      (exec* conn (string-append "CREATE UNIQUE INDEX IF NOT EXISTS idx_note_links_unique "
                                 "ON note_links (src_note_id, target_fold)")))))

(define m-0075-job-progress
  (migration "0075-job-progress"
    (lambda (conn)
      ;; TR-9 (#233) — HOW FAR THROUGH IS THIS JOB? A job row has said what it
      ;; IS and whether it is live since migration 0009, and nothing has ever
      ;; said how much of it is done. For every kind that is one model call
      ;; there was nothing to say; a translation of a long document is up to 24
      ;; sequential calls (#232), so "running" covers a minute during which the
      ;; only honest thing the console could show was a clock.
      ;;
      ;; TWO NULLABLE COLUMNS AND NO BACKFILL, which is what keeps the field
      ;; honest rather than merely present: NULL means this kind does not
      ;; report progress, and the projection WITHDRAWS the pair rather than
      ;; reporting 0 of 0 (PULL-11e, RED-20). A kind that knows its unit count
      ;; says so; every other kind is untouched and reads exactly as before.
      ;;
      ;; INTEGER, not a percentage: the units are the work's own (sections
      ;; here), and a percentage computed in the handler is a number nothing
      ;; can check against the thing it describes.
      (exec* conn "ALTER TABLE jobs ADD COLUMN progress_done INTEGER")
      (exec* conn "ALTER TABLE jobs ADD COLUMN progress_total INTEGER"))))

(define m-0076-plugin-seals
  (migration "0076-plugin-seals"
    (lambda (conn)
      ;; SEAL-1: the ledger of columns a plugin seals under the platform key.
      ;;
      ;; The rotation CLI carries a hardcoded list, so a plugin that sealed a
      ;; column had no way to be walked and the row became unopenable the day
      ;; TMACH_SECRET_KEY_OLD was dropped. A plugin now declares `(provide
      ;; secrets)` and the loader validates it; this table is the part that
      ;; survives the plugin being UNINSTALLED, which is the case an in-memory
      ;; registry cannot serve: its table is still in the database and its rows
      ;; still need rotating.
      ;;
      ;; WRITTEN AT BOOT, NEVER DELETED. `last_seen_epoch` moves while a plugin
      ;; still declares the column, so `status` can name a row whose plugin is
      ;; gone instead of silently ignoring it.
      ;;
      ;; `context_template` is the authority's data, not a convenience: the
      ;; platform spells an AAD `<column>:<id>`, and a plugin may have spelled
      ;; it `<table>.<id>.<column>`. Recomposing the wrong one fails the GCM tag
      ;; and `rewrap` stops on the first row, so the declaration carries the
      ;; template the rows were written under.
      ;;
      ;; Plugin rows only (`plugin_id` NOT NULL): the platform's own 25 columns
      ;; stay in the CLI's lists, where the coverage test compares them with the
      ;; declarations.
      (exec* conn (string-append
                   "CREATE TABLE plugin_seals ("
                   "  plugin_id TEXT NOT NULL,"
                   "  tbl TEXT NOT NULL,"
                   "  col TEXT NOT NULL,"
                   "  id_columns TEXT NOT NULL,"
                   "  context_template TEXT NOT NULL,"
                   "  form TEXT NOT NULL DEFAULT 'text',"
                   "  first_seen_epoch INTEGER NOT NULL,"
                   "  last_seen_epoch INTEGER NOT NULL,"
                   "  PRIMARY KEY (tbl, col))"))
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_plugin_seals_plugin ON plugin_seals (plugin_id)"))))

(define m-0077-email-contacts
  (migration "0077-email-contacts"
    (lambda (conn)
      ;; AN EXTERNAL PARTY IS NOT A USER, and the difference is the whole reason
      ;; this table exists. `users` is a person who can sign in; a broker, a
      ;; supplier and a customer cannot, and giving them a user row to hold an
      ;; address would hand them a credential they must never have.
      ;;
      ;; THE ADDRESS IS THE ERASURE SUBJECT, so it lives here and on the delivery
      ;; row and nowhere else. The audit log is chained, exported and kept through
      ;; an erasure (DEL-7), so no entry about a contact carries the address —
      ;; only the contact id, which is what `contact-delete!` removes.
      ;;
      ;; THE UNIQUE INDEX IS ON `lower(address)`, because an address is compared
      ;; case-insensitively in practice and the platform already lowercases for
      ;; the reset limiter. Both dialects support an expression index, and storing
      ;; a lowercased copy would change the address the operator typed.
      ;;
      ;; `status` is the suppression, and it is a column rather than a second
      ;; table: a suppression is a fact about this contact, and a separate list
      ;; would need its own erasure path and its own join.
      (exec* conn (string-append
                   "CREATE TABLE email_contacts ("
                   "  id TEXT PRIMARY KEY,"
                   "  org_id TEXT NOT NULL,"
                   "  address TEXT NOT NULL,"
                   "  name TEXT,"
                   "  org_name TEXT,"
                   "  locale TEXT NOT NULL DEFAULT 'en',"
                   "  status TEXT NOT NULL DEFAULT 'active',"
                   "  suppressed_reason TEXT,"
                   "  suppressed_epoch BIGINT,"
                   "  created_by TEXT,"
                   "  created_epoch BIGINT NOT NULL,"
                   "  updated_epoch BIGINT NOT NULL)"))
      (exec* conn "CREATE UNIQUE INDEX IF NOT EXISTS idx_email_contacts_addr ON email_contacts (org_id, lower(address))")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_email_contacts_org ON email_contacts (org_id, created_epoch)")

      ;; A LINK THAT LETS SOMEBODY WITHOUT AN ACCOUNT ACT. It cannot live in
      ;; `activation_tokens`, which is keyed on `user_id` and whose purposes are
      ;; `activate` and `reset`: a token that names a user is a token that can be
      ;; redeemed into a session, and an external party must never have one.
      ;;
      ;; `purpose` is a closed vocabulary checked by the writer, and it is what
      ;; stops a reply token being spent as an action token — the same defect
      ;; migration 0070 fixed for the two mailed-token purposes.
      (exec* conn (string-append
                   "CREATE TABLE email_action_tokens ("
                   "  id TEXT PRIMARY KEY,"
                   "  contact_id TEXT NOT NULL,"
                   "  org_id TEXT NOT NULL,"
                   "  purpose TEXT NOT NULL,"
                   "  token_hash TEXT NOT NULL,"
                   "  subject_id TEXT,"
                   "  expires_at BIGINT NOT NULL,"
                   "  used_at BIGINT,"
                   "  created_epoch BIGINT NOT NULL)"))
      (exec* conn "CREATE UNIQUE INDEX IF NOT EXISTS idx_email_action_tokens_hash ON email_action_tokens (token_hash)")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_email_action_tokens_contact ON email_action_tokens (contact_id, created_epoch)")

      ;; THE ERASURE LINK. A contact's deliveries are found through this column,
      ;; and `contact-delete!` removes them: the delivery row is about that person,
      ;; so a request to be forgotten takes it, together with the replies they sent
      ;; (found through the same column on `inbound_messages`). The audit log keeps
      ;; the fact that sends happened, without the address.
      (exec* conn "ALTER TABLE email_deliveries ADD COLUMN contact_id TEXT")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_email_contact ON email_deliveries (contact_id)"))))

(define m-0078-email-external
  (migration "0078-email-external"
    (lambda (conn)
      ;; AN EXTERNAL MESSAGE IS A DELIVERY ROW WITH THREE MORE FACTS: which company
      ;; spent it, which template composed it, and what makes it the same message
      ;; as one already queued.
      ;;
      ;; `org_id` is the budget holder and the erasure subject, and it is NOT
      ;; derivable from `team_id` at read time without a join that every list would
      ;; have to remember.
      ;;
      ;; `template` is the closed registry id, so a dead letter says which message
      ;; kind failed rather than only its subject.
      ;;
      ;; `dedupe_key` is what stops a double-click or a retry queueing the same
      ;; message twice. The claim already prevents a double SEND of one row; this
      ;; prevents a second ROW. The index is PARTIAL — only pending rows — because
      ;; a settled row must not block a legitimate later send of the same kind.
      (exec* conn "ALTER TABLE email_deliveries ADD COLUMN org_id TEXT")
      (exec* conn "ALTER TABLE email_deliveries ADD COLUMN template TEXT")
      (exec* conn "ALTER TABLE email_deliveries ADD COLUMN dedupe_key TEXT")
      ;; THE REPLY ADDRESS IS PART OF THE MESSAGE, so it is stored with it. It
      ;; cannot be derived at send time: the token is hashed at rest, and a header
      ;; composed from a hash is a header nobody can reply to.
      (exec* conn "ALTER TABLE email_deliveries ADD COLUMN reply_to TEXT")
      (exec* conn (string-append
                   "CREATE UNIQUE INDEX IF NOT EXISTS idx_email_dedupe ON email_deliveries (dedupe_key) "
                   "WHERE dedupe_key IS NOT NULL AND status = 'pending'"))
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_email_org ON email_deliveries (org_id, created_epoch)"))))

(define m-0079-inbound-mailbox
  (migration "0079-inbound-mailbox"
    (lambda (conn)
      ;; ONE OPTIONAL MAILBOX, TWO CONSUMERS. A bounce report and a reply are both
      ;; "mail that comes back", so they share one mailbox, one credential and one
      ;; poller; the split is at the first parse, not at the mailbox. An instance
      ;; may run neither consumer, one, or both, and the shipped state is `none` —
      ;; an upgrade must not start reading a mailbox, the same rule the transport
      ;; follows.
      ;;
      ;; `mode` is the ingestion mechanism, and the vocabulary holds only the one
      ;; that exists: `imap`, read through `curl`, which is already in the closure
      ;; and already shelled out to. `none` is the shipped state. `maildir` and
      ;; `webhook` are recorded in the design as the alternatives and are not in
      ;; this column's vocabulary until they are implemented — a mode an operator
      ;; can set and nothing reads is what a closed vocabulary prevents.
      ;;
      ;; `consumers` is a JSON document rather than two columns, because it is one
      ;; closed vocabulary and the writer normalizes it — the shape
      ;; `instance-categories` already uses.
      ;;
      ;; `last_uid` AND `uidvalidity` ARE STORED TOGETHER, and that is the whole
      ;; safety of an IMAP consumer: when UIDVALIDITY changes the UID space was
      ;; reset, so the poller re-syncs rather than trusting a UID that now names a
      ;; different message. Losing that pair is how an IMAP consumer duplicates or
      ;; silently skips mail.
      (exec* conn (string-append
                   "CREATE TABLE inbound_mailbox ("
                   "  id TEXT PRIMARY KEY,"
                   "  mode TEXT NOT NULL DEFAULT 'none',"
                   "  host TEXT,"
                   "  port INTEGER,"
                   "  security TEXT NOT NULL DEFAULT 'tls',"
                   "  username TEXT,"
                   "  password TEXT,"
                   "  folder TEXT NOT NULL DEFAULT 'INBOX',"
                   "  consumers TEXT NOT NULL DEFAULT '{}',"
                   "  last_uid TEXT,"
                   "  uidvalidity TEXT,"
                   "  active INTEGER NOT NULL DEFAULT 0,"
                   "  last_poll_epoch BIGINT,"
                   "  last_poll_ok INTEGER,"
                   "  last_error TEXT,"
                   "  updated_by TEXT,"
                   "  updated_epoch BIGINT)")))))

(define m-0080-dkim
  (migration "0080-dkim"
    (lambda (conn)
      ;; DKIM IS WHAT MAKES DMARC ALIGNMENT POSSIBLE FOR AN EXTERNAL MESSAGE. SPF
      ;; authenticates the ENVELOPE sender, and an external message's envelope
      ;; sender is the VERP bounce address, so SPF alone cannot carry DMARC for it.
      ;; A signature with `d=<the From domain>` aligns whatever the envelope says.
      ;;
      ;; `dkim_key` IS A SEALED COLUMN and is listed in `CREDENTIAL-SECRETS` in the
      ;; same commit as this table, or `rewrap` cannot rotate it and every message
      ;; stops being signed at the first key rotation with nothing failing.
      ;;
      ;; `dkim_domain` is nullable and defaults to the From address's domain, which
      ;; is the only domain the instance may honestly claim. It exists so a
      ;; deployment that sends from a subdomain can sign as the parent, which is
      ;; what relaxed alignment allows and what a DMARC record on the parent needs.
      (exec* conn "ALTER TABLE email_transport ADD COLUMN dkim_selector TEXT")
      (exec* conn "ALTER TABLE email_transport ADD COLUMN dkim_key TEXT")
      (exec* conn "ALTER TABLE email_transport ADD COLUMN dkim_domain TEXT"))))

(define m-0081-inbound-messages
  (migration "0081-inbound-messages"
    (lambda (conn)
      ;; A REPLY THAT ARRIVED, stored so the product can show it. The platform does
      ;; not try to understand prose: it resolves the reply token, records who it
      ;; came from and what it said, and stops. Raising an inbox item is the
      ;; product's job, because the inbox is a plugin and core may not require one.
      ;;
      ;; `token_id` is the credential that authorized the message, so a reply can be
      ;; traced to the exact outbound message it answers. `raw_sha256` is the
      ;; deduplication key: delivery is at-least-once, and a poller that restarts
      ;; sees the same message again.
      ;;
      ;; `state` is `stored` for a reply whose token was unspent, and `quarantined`
      ;; for one that arrived after the token expired or was already used: the
      ;; product may show it and may not act on it. A reply is never deleted for
      ;; being late, because the person who wrote it is waiting for an answer.
      ;;
      ;; `body` is the message's own words, so it is CONTENT and not a composed
      ;; notification — the one place in this subsystem where that is true. It is
      ;; bounded at the write and it is the reason `inbound_messages` is a separate
      ;; table from `email_deliveries`.
      (exec* conn (string-append
                   "CREATE TABLE inbound_messages ("
                   "  id TEXT PRIMARY KEY,"
                   "  org_id TEXT NOT NULL,"
                   "  contact_id TEXT,"
                   "  token_id TEXT,"
                   "  message_id TEXT,"
                   "  from_address TEXT,"
                   "  subject TEXT,"
                   "  body TEXT,"
                   "  raw_sha256 TEXT NOT NULL,"
                   "  received_epoch BIGINT NOT NULL,"
                   "  state TEXT NOT NULL DEFAULT 'stored')"))
      (exec* conn "CREATE UNIQUE INDEX IF NOT EXISTS idx_inbound_sha ON inbound_messages (raw_sha256)")
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_inbound_org ON inbound_messages (org_id, received_epoch)"))))

;; A note may be marked as a TEMPLATE: an ordinary note whose body, format and
;; tags the console copies into a new note. A flag on the note rather than a
;; table of templates or a reserved tag: a template is edited, shared and made
;; private with the note tools people already have, and a tag is the team's own
;; vocabulary, which the platform should not take a word out of.
;;
;; INTEGER and not BOOLEAN, because the two dialects spell a boolean
;; differently. DEFAULT 0, so every note that exists stays an ordinary note.
(define m-0082-note-template
  (migration "0082-note-template"
    (lambda (conn)
      (exec* conn "ALTER TABLE notes ADD COLUMN is_template INTEGER NOT NULL DEFAULT 0"))))

;; 0084, because main took 0083 for the anchor receipt's post-quantum signature while this
;; branch was open. The number is the only thing that changed: a migration that has not run
;; on an instance yet is not part of its history, so renumbering it is free.
;;
;; The bundle ticket (#43) was a `make-hash` in the server process, and that is wrong in two ways
;; that only show up on a real deployment. A ticket minted by one replica was unknown to the
;; replica that served the next request, so a load-balanced instance answered 401 on a ticket it
;; had just issued — the one failure the ticket exists to prevent. And the hash was swept only
;; when another ticket was minted, so an instance that stopped minting kept every ticket it had
;; ever issued until the process restarted.
;;
;; A row is the natural home: the platform already has a connection on the request path, and two
;; replicas agree by construction. `expires_epoch` is BIGINT and not a TEXT timestamp because the
;; sweep compares it in SQL and `CURRENT_TIMESTAMP`'s format differs by dialect — the trap
;; migrations 0038 through 0041, 0046 and 0048 each name.
;;
;; `token` is the PRIMARY KEY, so a collision is a refused insert rather than a silently replaced
;; ticket. `plugin` is a COLUMN rather than something the caller compares afterwards: a ticket is
;; scoped to one plugin's bundle, and a check the caller has to remember is one it can forget.
(define m-0084-bundle-tickets
  (migration "0084-bundle-tickets"
    (lambda (conn)
      (exec* conn (string-append
                   "CREATE TABLE bundle_tickets ("
                   "  token TEXT PRIMARY KEY,"
                   "  plugin TEXT NOT NULL,"
                   "  user_id TEXT NOT NULL,"
                   "  team_id TEXT NOT NULL,"
                   "  created_epoch BIGINT NOT NULL,"
                   "  expires_epoch BIGINT NOT NULL)"))
      ;; the sweep's own query: every row past its expiry, across every plugin
      (exec* conn "CREATE INDEX IF NOT EXISTS idx_bundle_tickets_expiry ON bundle_tickets (expires_epoch)"))))

;; 0083 — anchor receipts carry a second, post-quantum signature (ANCHOR-11).
;; Both columns are NULL on every existing receipt and on every receipt an
;; instance with no TMACH_ANCHOR_PQ_KEY emits, so the upgrade changes nothing.
;; TEXT, as `signature` and `public_key` are: hex, 9,254 and 5,184 characters.
(define m-0083-anchor-pq
  (migration "0083-anchor-pq"
    (lambda (conn)
      (exec* conn "ALTER TABLE anchor_receipts ADD COLUMN pq_signature TEXT")
      (exec* conn "ALTER TABLE anchor_receipts ADD COLUMN pq_public_key TEXT"))))

;; 0085 — MCP servers added while TMach is running (#358). There is no `command`
;; column on purpose: a local program is added in the config file only. `token` is
;; sealed (domain/mcp/stored.rkt) and is NULL for a server that needs none.
(define m-0085-mcp-servers
  (migration "0085-mcp-servers"
    (lambda (conn)
      (exec* conn (string-append
                   "CREATE TABLE mcp_servers ("
                   "  id TEXT PRIMARY KEY,"
                   "  name TEXT NOT NULL UNIQUE,"
                   "  url TEXT NOT NULL,"
                   "  token TEXT,"
                   "  timeout_seconds INTEGER NOT NULL,"
                   "  enabled INTEGER NOT NULL DEFAULT 1,"
                   "  created_by TEXT NOT NULL,"
                   "  created_epoch BIGINT NOT NULL,"
                   "  updated_epoch BIGINT NOT NULL)")))))

(define all-migrations (list m-0001-core m-0002-notes m-0003-quota m-0004-tools m-0005-translate m-0006-saas m-0007-features m-0008-documents m-0009-jobs m-0010-prospects m-0011-prospect-signals m-0012-prospect-company m-0013-prospect-attributes m-0014-onboarding-experiences m-0015-onboarding-assets m-0016-orgs
                             m-0017-workflows m-0018-user-locale m-0019-repo m-0020-s3 m-0021-repo-text m-0022-fold-documents
                             m-0023-instance-settings m-0024-l10n m-0025-sharing m-0026-doc-triggers m-0027-kg m-0028-executors m-0029-org-domain m-0030-recovery-codes m-0031-claim-token m-0032-session-policy m-0033-audit-seq m-0034-reviews m-0035-quota-bigint m-0036-object-metadata m-0037-review-chain m-0038-job-runtime m-0039-upload-age
                             m-0040-executor-state m-0041-job-queued-age m-0042-executor-admin-state m-0043-job-release m-0044-job-purge m-0045-legal-hold m-0046-audit-reads m-0047-audit-chain m-0048-idempotency m-0049-login-throttle m-0050-blob-staging m-0051-job-schedules m-0052-user-timezone m-0053-schedule-cadence m-0054-webhooks m-0055-worker-token-rotation m-0056-feeds m-0057-annotations m-0058-anchor-receipts
                             m-0059-feed-items m-0060-trigger-attrs m-0061-redactions
                             m-0062-model-requests m-0063-model-request-operation
                             m-0064-chunk-vectors m-0065-help-corpus
                             m-0066-job-finished-age m-0067-model-request-job
                             m-0068-note-tags m-0069-email
                             m-0070-token-purpose m-0071-research-sources
                             m-0072-mail-verify-tls m-0073-note-format
                             m-0074-note-links m-0075-job-progress m-0076-plugin-seals
                             m-0077-email-contacts m-0078-email-external
                             m-0079-inbound-mailbox m-0080-dkim m-0081-inbound-messages
                             m-0082-note-template m-0083-anchor-pq m-0084-bundle-tickets
                             m-0085-mcp-servers))
