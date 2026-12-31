#lang racket/base

;; #128 job 2: operator-facing variables are read through ONE accessor,
;; which tries TMACH_<name> and falls back to TELEMACHUS_<name>.
(require (only-in "../config.rkt" tmach-env))

;; cli/telemachus-docs.rkt — generate the reference documentation from the source
;; of truth, and gate drift (slice 60, DOCGEN-1…6).
;;
;;   telemachus-docs describe                         # the model, as JSON, to stdout
;;   telemachus-docs render  [--out DIR] [--locale xx] [--locales DIR]
;;   telemachus-docs check   [--out DIR] [--locale xx] [--locales DIR]
;;   telemachus-docs render|check --plugin <id> --out DIR    # ONE plugin's reference
;;
;; `--plugin` renders a single plugin's tools, workflows, routes and the
;; permissions those name, and omits the platform's own pages (`openapi.json`,
;; `plugins.md`, `sdk.md`) and the role matrix — none of which is a fact about
;; that plugin. `--out` is REQUIRED with it, because `docs/reference/` is the
;; instance's reference and is gated for drift: writing a plugin's pages into it
;; would fail the gate for everybody, and checking a plugin against it would
;; report the plugin's own pages as missing.
;;       regenerate, diff, exit 1 on drift. With no --locale it checks English
;;       AND every locale directory committed under --out, derived from what is
;;       there rather than from a list anybody has to remember.
;;
;; `describe` EVALUATES the modules — the tool registry, the plugin loader, the
;; workflow specs, the permission catalog, the route table — and emits one JSON
;; model. `render` turns the model into Markdown under docs/reference/ plus
;; strings.json, the JSON surface that makes every description a `doc.*` message
;; the Localization Manager can translate. `check` is the CI gate: byte-identical
;; output or a non-zero exit.
;;
;; Deterministic on purpose (DOCGEN-6): every list is sorted, every object's keys
;; are written in sorted order, and the app version is the only input that is not
;; source. A hasheq's iteration order is NOT stable across Racket processes, so
;; nothing here calls write-json on a hash; see `json-out`.

(require racket/list racket/string racket/file racket/port racket/path
         json
         "../config.rkt"
         "../domain/agent/registry.rkt"
         "../domain/agent/plugins.rkt"
         (only-in "../domain/agent/tools.rkt")            ; registers the built-in catalog
         (only-in "../domain/repo/index-tools.rkt")       ; …and the indexing tools
         (only-in "../domain/repo/doc-tools.rkt")         ; …and the pipeline tools
         (only-in "../domain/kg/kg-tools.rkt")            ; …and the knowledge-graph tools
         ;; …and the retrieval tool (#189 step 6). It needs a line of its own where
         ;; `index-tools` and `embed-tools` would have been covered anyway: the CLI
         ;; loads the plugins, and `doc-indexer` requires both of those for its two
         ;; workflows, so their tools reach the reference either way. NOTHING owns a
         ;; workflow over `repo_retrieve`, so without this line it is registered only
         ;; by `server/main.rkt` — the tool would be live on every instance and absent
         ;; from the generated reference, with the drift gate green because the
         ;; committed page was rendered in that same state. #110 r3's side-effect-
         ;; require trap, met from the generator's side.
         (only-in "../domain/repo/retrieve-tools.rkt")
         ;; #192's two, for the same reason. `transcribe-documents` lives in
         ;; `doc-indexer`, which does require this module — but relying on that is
         ;; relying on a plugin being loaded, and the CLI skips symlinked plugins
         ;; deliberately.
         (only-in "../domain/repo/voice-tools.rkt")
         ;; #245's one, same trap again: `note_autotag` is registered by
         ;; `note-tools.rkt`, which the SERVER instantiates through
         ;; server/api/content.rkt and no plugin owns at all — so without this
         ;; line the tool is live on every instance and absent from tools.md,
         ;; with the drift gate agreeing because the committed page was rendered
         ;; in that state.
         (only-in "../domain/notes/note-tools.rkt")
         "../domain/flow/run.rkt"
         "../domain/flow/spec.rkt"
         "../domain/authz/permissions.rkt"
         "../domain/i18n/catalog.rkt"
         "../server/routes.rkt"
         ;; the generator itself, shared with the server, which describes its own
         ;; LIVE route table with it (GET /api/openapi.json)
         "../server/openapi.rkt")

;; Exported FOR test/openapi-tests.rkt. #110 r4's rule is that an export with a
;; test behind it is not an over-wide export; nothing else in the tree requires
;; this module, and `oa-paths`' refusal in particular cannot be reached any other
;; way — the committed document is by definition one that did not collide.
(provide describe render-openapi route-key route-id ROUTE-ID-PREFIX
         oa-path-template oa-parameters oa-tag oa-security oa-paths
         OPENAPI-VERSION OPENAPI-NOTE
         ;; 0.13.0: the per-plugin reference. `render-all` and `plugin-out-required`
         ;; are exported FOR test/plugin-docs-tests.rkt — the PAGE SET a plugin
         ;; gets and the refusal that keeps it out of docs/reference are the two
         ;; decisions the command makes, and neither is reachable through the
         ;; committed pages (there are none for a plugin). `locales-dir` is
         ;; exported because the page set is rendered through it.
         render-all plugin-out-required locales-dir default-out)

(define (usage)
  (eprintf (string-append
            "usage: telemachus-docs <describe|render|check> [--out DIR] [--locale xx] [--locales DIR]\n"
            "       telemachus-docs <render|check> --plugin <id> --out DIR [--locale xx] [--locales DIR]\n"))
  (exit 2))

(define (split-flags args)
  (let loop ([xs args] [pos '()] [opts (hasheq)])
    (cond
      [(null? xs) (values (reverse pos) opts)]
      [(and (member (car xs) '("--out" "--locale" "--locales" "--plugin")) (pair? (cdr xs)))
       (loop (cddr xs) pos (hash-set opts (string->symbol (substring (car xs) 2)) (cadr xs)))]
      [else (loop (cdr xs) (cons (car xs) pos) opts)])))

(define (repo-root) (simplify-path (build-path impl-root 'up 'up)))
(define (default-out) (build-path (repo-root) "docs" "reference"))
(define (locales-dir opts) (hash-ref opts 'locales (or (tmach-env "LOCALES") (path->string (build-path impl-root "locales")))))

;; ---- describe --------------------------------------------------------------------
(define (js-get h k [d 'null]) (if (hash? h) (hash-ref h k d) d))

(define (describe #:plugin [plugin #f])
  ;; #:skip-links? — the committed reference describes the COMMITTED tree. A
  ;; downstream plugin symlinked in for local development is somebody else's, and
  ;; documenting it here would fail the drift gate everywhere that link is absent.
  (load-plugins! (build-path impl-root "plugins") #:skip-links? #t)
  (define tools
    (sort
     (for/list ([t (in-list (all-tools))])
       (define fn (js-get (tool-schema t) 'function (hasheq)))
       (hasheq 'name (tool-name t)
               'description (let ([d (js-get fn 'description "")]) (if (string? d) d ""))
               'permission (or (tool-perm t) 'null)
               'source (tool-source t)
               'agent (tool-agent? t)
               'parameters (js-get fn 'parameters (hasheq))))
     string<? #:key (lambda (t) (hash-ref t 'name))))
  (define workflows
    (sort
     (for/list ([w (in-list (plugin-workflows))])
       (define spec (hash-ref w 'spec))
       (hasheq 'slug (spec-slug spec)
               'plugin (hash-ref w 'plugin)
               'name (hash-ref spec 'name (spec-slug spec))
               'description (hash-ref spec 'description "")
               'version (hash-ref spec 'version 1)
               'max_steps (spec-max-steps spec)
               'start (spec-start spec)
               'input (hash-ref spec 'input (hasheq))
               'steps (spec-steps spec)))
     string<? #:key (lambda (w) (hash-ref w 'slug))))
  (define permissions
    (for/list ([p (in-list (all-permissions))])
      (hasheq 'name p 'tier (permission-tier p) 'description (permission-doc p))))
  (define roles
    (for/list ([k (in-list builtin-role-keys)])
      (hasheq 'key k 'name (hash-ref builtin-role-names k k)
              'tier (if (org-role-key? k) "org" "team")
              'permissions (hash-ref builtin-role-perms k '()))))
  (define routes (route-rows ROUTES))
  (define plugins
    (sort (for/list ([p (in-list (loaded-plugins))])
            (hasheq 'id (hash-ref p 'id) 'name (hash-ref p 'name) 'version (hash-ref p 'version)
                    'description (hash-ref p 'description "")
                    'tools (sort (hash-ref p 'tools '()) string<?)
                    'workflows (sort (hash-ref p 'workflows '()) string<?)
                    ;; the plugin's job kinds (issue #21) — the model carried them
                    ;; from the loader but this projection dropped the key, so the
                    ;; column rendered "—" for a plugin that has one
                    'job_kinds (sort (hash-ref p 'job_kinds '()) string<?)
                    ;; LAY-7: the content types this plugin claims a reader for.
                    ;; Projected explicitly for the same reason job_kinds is —
                    ;; a key dropped here renders as "—" for a plugin that has one.
                    'extractors (sort (hash-ref p 'extractors '()) string<?)
                    ;; the page policy (0.13.0). This projection dropped it, so the CSP
                    ;; column read "strict" for every plugin whatever its manifest said —
                    ;; the job_kinds shape a third time, found when a plugin first asked
                    ;; for a mode other than the default.
                    'csp (hash-ref p 'csp "strict")
                    'routes (sort (hash-ref p 'routes '()) string<?)
                    ;; G13: which of those need no credential. Its own column in
                    ;; plugins.md, so an operator sees a public route as its own
                    ;; fact rather than spotting a marker inside a list.
                    'public_routes (sort (hash-ref p 'public_routes '()) string<?)))
          string<? #:key (lambda (p) (hash-ref p 'id))))
  ;; the plugins' authenticated routes, in api.md beside the core ones
  (define proutes (plugin-route-rows (plugin-routes)))
  ;; every route permission must be described, like every role permission is
  (for ([r (in-list ROUTES)]) (when (rt-perm r) (permission-doc (rt-perm r))))
  (for ([r (in-list proutes)]) (when (string? (hash-ref r 'permission)) (permission-doc (hash-ref r 'permission))))
  ;; ---- per-plugin rendering (0.13.0) -------------------------------------
  ;; `--plugin <id>` asks for ONE plugin's reference: its tools, its workflows,
  ;; its routes and the permissions those name. The platform's own pages are not
  ;; part of it (see `render-all`), and the core route table is emptied rather
  ;; than filtered, because a plugin contributes no core routes — an unfiltered
  ;; table here would describe the whole instance under a plugin's name.
  ;;
  ;; An unknown id is REFUSED rather than answered with an empty document: a
  ;; reference that is silent about why it is empty is the failure mode a
  ;; generated page can least afford (#119's shape).
  (when plugin
    (define ids (map (lambda (p) (hash-ref p 'id)) (loaded-plugins)))
    (unless (member plugin ids)
      (raise-user-error 'telemachus-docs
                        "no plugin ~a is loaded. Loaded: ~a"
                        plugin (if (null? ids) "(none)" (string-join ids ", ")))))
  (define (mine? owner) (or (not plugin) (equal? owner plugin)))
  (define kept-tools (filter (lambda (x) (mine? (hash-ref x 'source))) tools))
  (define kept-workflows (filter (lambda (x) (mine? (hash-ref x 'plugin))) workflows))
  (define kept-proutes (filter (lambda (x) (mine? (hash-ref x 'plugin))) proutes))
  (define kept-plugins (filter (lambda (x) (mine? (hash-ref x 'id))) plugins))
  ;; The permissions a plugin's own tools and routes NAME, and nothing else. The
  ;; catalog entry comes from the platform's list, so a plugin cannot document a
  ;; permission into existence (MTX-9) — a name with no catalog row is dropped,
  ;; and `describe` above has already refused a route or tool naming an
  ;; undescribed one.
  (define kept-perms
    (if (not plugin)
        permissions
        (let* ([named (append (for/list ([x (in-list kept-tools)]
                                        #:when (string? (hash-ref x 'permission)))
                                (hash-ref x 'permission))
                              (for/list ([x (in-list kept-proutes)]
                                        #:when (string? (hash-ref x 'permission)))
                                (hash-ref x 'permission)))]
               [want (remove-duplicates named)])
          (for/list ([p (in-list permissions)] #:when (member (hash-ref p 'name) want)) p))))
  (hasheq 'version app-version 'tools kept-tools 'workflows kept-workflows
          'permissions kept-perms
          ;; a plugin reference has no roles: the role matrix is the INSTANCE's,
          ;; and rendering it under a plugin's name would print every role on a
          ;; page about one plugin's routes
          'roles (if plugin '() roles)
          'routes (if plugin '() routes)
          'plugin_routes kept-proutes 'plugins kept-plugins
          'plugin (or plugin #f)))

(define (strings-of model)
  (define h (make-hash))
  (for ([t (in-list (hash-ref model 'tools))])
    (hash-set! h (string-append "doc.tool." (hash-ref t 'name)) (hash-ref t 'description))
    (for ([(pk pv) (in-hash (hash-ref (hash-ref t 'parameters) 'properties (hasheq)))])
      (define d (js-get pv 'description #f))
      (when (string? d) (hash-set! h (format "doc.tool.~a.~a" (hash-ref t 'name) pk) d))))
  (for ([w (in-list (hash-ref model 'workflows))])
    (hash-set! h (string-append "doc.workflow." (hash-ref w 'slug) ".name") (hash-ref w 'name))
    (hash-set! h (string-append "doc.workflow." (hash-ref w 'slug)) (hash-ref w 'description)))
  (for ([p (in-list (hash-ref model 'permissions))])
    (hash-set! h (string-append "doc.perm." (hash-ref p 'name)) (hash-ref p 'description)))
  (for ([r (in-list (append (hash-ref model 'routes) (hash-ref model 'plugin_routes '())))])
    (hash-set! h (route-id r) (hash-ref r 'description)))
  (for ([p (in-list (hash-ref model 'plugins))])
    (hash-set! h (string-append "doc.plugin." (hash-ref p 'id)) (hash-ref p 'description)))
  ;; an empty description is not a message — and not documentation either
  (for ([(k v) (in-hash h)]) (when (string=? (string-trim v) "") (hash-remove! h k)))
  (for/hash ([(k v) (in-hash h)]) (values (string->symbol k) v)))

;; ---- rendering --------------------------------------------------------------------------
;; `L` resolves a prose id to the locale's text, falling back to English (the
;; model's own string). Structure is never translated.
(define (make-localizer locale ldir)
  (cond
    [(or (not locale) (string=? locale "en")) (lambda (id en) en)]
    [else
     (define path (build-path ldir (string-append locale ".json")))
     (unless (file-exists? path) (error 'telemachus-docs "no catalog for locale ~a at ~a" locale path))
     (define cat (read-catalog path))
     (lambda (id en)
       (define m (catalog-ref cat id))
       (define t (and m (msg-text m)))
       (if (and (string? t) (not (string=? t ""))) t en))]))

(define (md-escape s) (regexp-replace* #rx"\\|" (regexp-replace* #rx"\n" s " ") "\\\\|"))
(define (code s) (string-append "`" s "`"))
(define (table headers rows)
  (string-append
   "| " (string-join headers " | ") " |\n"
   "|" (string-join (for/list ([_ headers]) "---") "|") "|\n"
   (string-join (for/list ([r (in-list rows)]) (string-append "| " (string-join (map md-escape r) " | ") " |")) "\n")
   "\n"))

(define (type-of-param pv)
  (define t (js-get pv 'type #f))
  (define e (js-get pv 'enum #f))
  (define items (js-get pv 'items #f))
  (string-append (cond [(string? t) t] [(list? t) (string-join t "|")] [else "any"])
                 (if (and (hash? items) (string? (js-get items 'type #f))) (string-append " of " (js-get items 'type)) "")
                 (if (list? e) (string-append " (" (string-join (map (lambda (x) (format "~a" x)) e) ", ") ")") "")))

(define (render-tools model L)
  (define tools (hash-ref model 'tools))
  (define plugin (hash-ref model 'plugin #f))
  (string-append
   "# Tools\n\n"
   (if plugin
       (format (string-append
                "The tools `~a` contributes, from its `(provide tools)`. Each checks its "
                "own permission when invoked; a workflow step also needs `tools:invoke`.\n\n")
               plugin)
       (string-append
        "Every tool a workflow step may use, from `define-tool` declarations and plugin "
        "registrations. Each tool checks its own permission when invoked; a workflow step "
        "also needs `tools:invoke`.\n\n"))
   "**Agent** says whether the conversational agent is OFFERED the tool. A tool whose "
   "required arguments are spec-authored — a label set, a JSON Schema, a template and "
   "its data, a form's own field names — is a workflow tool: nobody asks for it in a "
   "sentence, and a model handed one with no such structure invents it. It is not a "
   "permission and not the per-team switch; a workflow tool is registered, documented "
   "and dispatchable exactly as any other. Keeping them off that surface is also what "
   "makes the agent's whole tool list fit a 4,096-token window.\n\n"
   (if (null? tools)
       (if plugin (format "`~a` contributes no tools.\n" plugin) "No tools are registered.\n")
       "")
   (if (null? tools) ""
   (table '("Tool" "Agent" "Permission" "Source" "Description")
          (for/list ([t (in-list tools)])
            (list (code (hash-ref t 'name))
                  (if (hash-ref t 'agent #t) "yes" "—")
                  (let ([p (hash-ref t 'permission)]) (if (string? p) (code p) "—"))
                  (hash-ref t 'source)
                  (L (string-append "doc.tool." (hash-ref t 'name)) (hash-ref t 'description)))))
   )
   "\n"
   (apply string-append
          (for/list ([t (in-list tools)])
            (define params (hash-ref t 'parameters))
            (define props (js-get params 'properties (hasheq)))
            (define required (let ([r (js-get params 'required '())]) (if (list? r) r '())))
            (define pnames (sort (map (lambda (k) (format "~a" k)) (hash-keys props)) string<?))
            (string-append
             "## " (code (hash-ref t 'name)) "\n\n"
             (L (string-append "doc.tool." (hash-ref t 'name)) (hash-ref t 'description)) "\n\n"
             "Permission: " (let ([p (hash-ref t 'permission)]) (if (string? p) (code p) "none")) " · source: " (hash-ref t 'source) "\n\n"
             (if (null? pnames)
                 "No parameters.\n\n"
                 (table '("Parameter" "Type" "Required" "Description")
                        (for/list ([n (in-list pnames)])
                          (define pv (hash-ref props (string->symbol n)))
                          (list (code n) (type-of-param pv) (if (member n required) "yes" "no")
                                (L (format "doc.tool.~a.~a" (hash-ref t 'name) n) (let ([d (js-get pv 'description "")]) (if (string? d) d "")))))))
             "\n")))))

(define (value->md v)
  (cond [(string? v) (code v)]
        [(hash? v) (code (json-line v))]
        [(list? v) (code (json-line v))]
        [else (code (format "~a" v))]))

;; one-line JSON with sorted keys, for step bindings
(define (json-line v)
  (cond
    [(hash? v) (string-append "{" (string-join (for/list ([k (in-list (sort (hash-keys v) string<? #:key (lambda (k) (format "~a" k))))])
                                                 (string-append (format "~s" (format "~a" k)) ":" (json-line (hash-ref v k)))) ",") "}")]
    [(list? v) (string-append "[" (string-join (map json-line v) ",") "]")]
    [(string? v) (format "~s" v)]
    [(eq? v 'null) "null"]
    [(boolean? v) (if v "true" "false")]
    [else (format "~a" v)]))

(define (render-workflows model L)
  (define wfs (hash-ref model 'workflows))
  (define plugin (hash-ref model 'plugin #f))
  (string-append
   "# Workflows\n\n"
   (if plugin
       (format (string-append
                "The workflows `~a` contributes. Each is a validated spec (the public "
                "contract, WF‑9); a team sees them under `GET /api/workflows` and runs one "
                "with `POST /api/workflows/<slug>/run {input}`. Declared inputs are "
                "required and typed.\n\n")
               plugin)
       (string-append
        "Workflows shipped by plugins. Each is a validated spec (the public contract, WF‑9); "
        "a team sees them under `GET /api/workflows` and runs one with "
        "`POST /api/workflows/<slug>/run {input}`. Declared inputs are required and typed.\n\n"))
   (if (null? wfs)
       (if plugin (format "`~a` ships no workflows.\n" plugin) "No workflows are registered.\n")
       "")
   (if (null? wfs) ""
   (table '("Workflow" "Plugin" "Version" "Steps" "Description")
          (for/list ([w (in-list wfs)])
            (list (code (hash-ref w 'slug)) (hash-ref w 'plugin) (format "~a" (hash-ref w 'version))
                  (format "~a" (length (hash-ref w 'steps)))
                  (L (string-append "doc.workflow." (hash-ref w 'slug)) (hash-ref w 'description)))))
   )
   "\n"
   (apply string-append
          (for/list ([w (in-list wfs)])
            (define input (hash-ref w 'input))
            (define ikeys (sort (map (lambda (k) (format "~a" k)) (hash-keys input)) string<?))
            (string-append
             "## " (code (hash-ref w 'slug)) " — " (L (string-append "doc.workflow." (hash-ref w 'slug) ".name") (hash-ref w 'name)) "\n\n"
             (L (string-append "doc.workflow." (hash-ref w 'slug)) (hash-ref w 'description)) "\n\n"
             "Plugin: " (code (hash-ref w 'plugin)) " · version " (format "~a" (hash-ref w 'version))
             " · max steps " (format "~a" (hash-ref w 'max_steps)) " · starts at " (code (hash-ref w 'start)) "\n\n"
             (if (null? ikeys)
                 "Takes no input.\n\n"
                 (string-append "Input:\n\n"
                                (table '("Name" "Type")
                                       (for/list ([k (in-list ikeys)]) (list (code k) (format "~a" (hash-ref input (string->symbol k))))))
                                "\n"))
             "Steps:\n\n"
             (table '("Step" "Uses" "Binding" "Next")
                    (for/list ([st (in-list (hash-ref w 'steps))])
                      (define uses (hash-ref st 'uses))
                      (define binding
                        (cond
                          [(equal? uses "map")
                           (string-append "over " (value->md (hash-ref st 'over)) " → "
                                          (code (hash-ref (hash-ref st 'step) 'uses)) " with "
                                          (value->md (hash-ref (hash-ref st 'step) 'with (hasheq))))]
                          [(equal? uses "choice")
                           (string-append "when " (value->md (hash-ref st 'when)) " then " (code (hash-ref st 'then))
                                          (let ([e (hash-ref st 'else #f)]) (if e (string-append " else " (code e)) "")))]
                          [else (value->md (hash-ref st 'with (hasheq)))]))
                      (define nxt (cond [(hash-ref st 'end #f) "end"]
                                        [(hash-ref st 'next #f) => (lambda (n) (code n))]
                                        [else "next in order"]))
                      ;; A MAP'S RETRY LIVES ON THE TEMPLATE, not on the step —
                      ;; `MAP-STEP-KEYS` is `(uses with retry)` — so reading it off
                      ;; `st` showed nothing for exactly the fan-outs that ask for
                      ;; one, which is every shipped drain. Found while surfacing
                      ;; `on_error` below.
                      (define tmpl (if (equal? uses "map") (hash-ref st 'step (hasheq)) st))
                      (define retry (let ([r (hash-ref tmpl 'retry #f)])
                                      (if (hash? r) (format " · retry ~a" (hash-ref r 'max 0)) "")))
                      ;; WF-11: which fan-outs tolerate a failing child is part of
                      ;; the public contract (WF-9), so the generated page says it.
                      ;; `"fail"` is the default and is left unsaid — a column that
                      ;; is only ever one value tells a reader nothing (#178).
                      (define oe (let ([v (hash-ref st 'on_error #f)])
                                   (if (and (equal? uses "map") (equal? v "continue"))
                                       " · on a child's error, continue"
                                       "")))
                      (list (code (hash-ref st 'id)) (code uses) binding
                            (string-append nxt retry oe))))
             "\n")))))

(define (render-permissions model L)
  (define perms (hash-ref model 'permissions))
  (define roles (hash-ref model 'roles))
  (define plugin (hash-ref model 'plugin #f))
  (define (granted? role p)
    (for/or ([g (in-list (hash-ref role 'permissions))]) (perm-matches? g p)))
  (string-append
   "# Permissions\n\n"
   (if plugin
       (format (string-append
                "The permissions `~a`'s tools and routes NAME, with the catalog's own "
                "description of each. A plugin contributes no permissions of its own "
                "(MTX‑9) — it asks for the platform's.\n\n")
               plugin)
       (string-append
        "Permissions are `resource:action` strings; roles are named sets of them. "
        "`instance:*` is held only by the operator and `org:*` only by a company's org role — "
        "neither is reachable from a team role, whatever wildcard it grants. A resource's "
        "owner holds every team-tier permission on it (owner-ok), and a grant on one "
        "resource delegates the permission it names.\n\n"))
   (if (null? perms)
       (if plugin (format "`~a` names no permission — its tools and routes need none.\n" plugin)
           "No permissions are registered.\n")
       "")
   (if (null? perms) ""
   (string-append
   "## Catalog\n\n"
   (table '("Permission" "Tier" "Description")
          (for/list ([p (in-list perms)])
            (list (code (hash-ref p 'name)) (hash-ref p 'tier)
                  (L (string-append "doc.perm." (hash-ref p 'name)) (hash-ref p 'description)))))
   ))
   ;; The role listing and the matrix are the INSTANCE's: a plugin reference
   ;; renders neither, so the section heading and its tables are skipped when the
   ;; model carries no roles rather than printed empty under a plugin's name.
   (if (null? roles) "" (string-append
   "\n## Built-in roles\n\n"
   (table '("Role" "Tier" "Grants")
          (for/list ([r (in-list roles)])
            (list (string-append (hash-ref r 'name) " (" (code (hash-ref r 'key)) ")") (hash-ref r 'tier)
                  (string-join (map code (hash-ref r 'permissions)) ", "))))
   "\n## Role matrix\n\n"
   "Which built-in role covers which permission (wildcards expanded).\n\n"
   (table (append '("Permission") (for/list ([r (in-list roles)]) (hash-ref r 'key)))
          (for/list ([p (in-list perms)] #:unless (regexp-match? #rx"\\*" (hash-ref p 'name)))
            (append (list (code (hash-ref p 'name)))
                    (for/list ([r (in-list roles)])
                      (if (and (granted? r (hash-ref p 'name))
                               ;; instance:* is never reachable from a role's wildcard
                               (not (and (equal? (hash-ref p 'tier) "instance") (equal? (hash-ref r 'tier) "team")))
                               (not (and (equal? (hash-ref p 'tier) "org") (equal? (hash-ref r 'tier) "team"))))
                          "✓" "")))))
   "\n"))))

(define (render-api model L)
  (define routes (hash-ref model 'routes))
  (define plugin (hash-ref model 'plugin #f))
  (string-append
   "# HTTP API\n\n"
   (if plugin
       (format (string-append
                "The HTTP routes `~a` contributes, mounted under `/api/x/~a/`. `auth` is "
                "the route's own declaration: **public** needs no credential, **bearer** a "
                "session or API token. The permission column says what a caller needs. A "
                "**role** permission is checked before the plugin's handler runs, so the "
                "table is the enforcement and not a description of it. A **resource** "
                "permission is weighed by the handler against the particular object it "
                "names, which also admits the OWNER and anyone holding a matching grant.\n\n")
               plugin plugin)
       (string-append
        "Every route the server dispatches, in matching order, from the declared route table "
        "(`server/routes.rkt`). `auth` is how a route authenticates: **public** needs no "
        "credential; **bearer** a session or API token; **provision** the hosted-mode "
        "provisioning token; **superadmin** and **org-admin** the two multi-tenancy planes. "
        "The permission column says what a caller needs. A **role** permission is checked "
        "by the dispatcher before the handler runs, so the table is the enforcement and not "
        "a description of it. A **resource** permission is weighed against the particular "
        "note or document by `can?`, which also admits the OWNER and anyone holding a "
        "matching grant — so a caller whose role does not carry it may still be admitted "
        "for one object, which is what sharing is. A feature flag, when named, must be on "
        "for the team.\n\n"
        "Path segments written `:name` are parameters; `*name` takes the rest of the path.\n\n"
        ;; the openapi.json page exists only in the INSTANCE's reference, so a
        ;; plugin reference must not link to it
        "A machine-readable form of this same table is "
        "[openapi.json](openapi.json) (OpenAPI 3.1), generated from the same source and "
        "gated by the same drift check. **It carries no request or response schemas** — "
        "those are not declared anywhere in the source either page is generated from, so "
        "neither page can tell you what to send. What the table declares rides in "
        "`x-tmach-*` on each operation.\n\n"))
   (if (null? routes) ""
       (string-append
        (table '("Method" "Path" "Auth" "Permission" "Checked" "Feature" "Description")
               (for/list ([r (in-list routes)])
                 (list (hash-ref r 'method) (code (hash-ref r 'path)) (hash-ref r 'auth)
                       (let ([p (hash-ref r 'permission)]) (if (string? p) (code p) "—"))
                       (let ([p (hash-ref r 'permission)])
                         (if (string? p) (hash-ref r 'scope "role") "—"))
                       (let ([f (hash-ref r 'feature)]) (if (string? f) (code f) "—"))
                       (L (route-id r) (hash-ref r 'description)))))
        "\n"))
   (let ([pr (hash-ref model 'plugin_routes '())])
     (cond
       [(null? pr) (if plugin (format "`~a` declares no routes.\n" plugin) "")]
       ;; In a plugin reference these routes ARE the page, and its intro has
       ;; already said how they authenticate — so the section is the table alone,
       ;; with no second explanation and no "matched after the core routes above",
       ;; which is a fact about the instance's table that is not here.
       [plugin
        (string-append
         "## Routes\n\n"
         (table '("Method"  "Path"  "Auth"  "Permission"  "Checked"  "Description")
                (for/list ([r (in-list pr)])
                  (list (hash-ref r 'method) (code (hash-ref r 'path))
                        (hash-ref r 'auth)
                        (let ([p (hash-ref r 'permission)]) (if (string? p) (code p) "—"))
                        (let ([p (hash-ref r 'permission)])
                          (if (string? p) (hash-ref r 'scope "role") "—"))
                        (L (route-id r) (hash-ref r 'description)))))
         "\n")]
       [else
        (string-append
         "## Plugin routes\n\n"
         "Routes contributed by loaded plugins, mounted under `/api/x/<plugin>/`. "
         "**Auth** is the route's own declaration. `bearer` — the default, and every route "
         "before G13 — needs a session or API token. Its permission, when named, is checked "
         "by the platform before the handler runs unless the route declares the `resource` "
         "scope, in which case the plugin's handler decides who may use the one object the "
         "route names and must refuse on its own — `Checked` says which of the two it is. "
         "`public` needs no credential at all: "
         "the handler gets no principal, so it has no team context and no `can?`, and it "
         "must read no team data unless the route carries something that identifies the "
         "team itself. A public route is still subject to the platform's request limits, "
         "and it is declared in the plugin's route table — never inferred from a path. "
         "Matched after the core routes above.\n\n"
         (table '("Method" "Path" "Plugin" "Auth" "Permission" "Checked" "Description")
                (for/list ([r (in-list pr)])
                  (list (hash-ref r 'method) (code (hash-ref r 'path)) (code (hash-ref r 'plugin))
                        (hash-ref r 'auth)
                        (let ([p (hash-ref r 'permission)]) (if (string? p) (code p) "—"))
                        (let ([p (hash-ref r 'permission)])
                          (if (string? p) (hash-ref r 'scope "role") "—"))
                        (L (route-id r) (hash-ref r 'description)))))
         "\n")]))))


(define (render-plugins model L)
  (define plugins (hash-ref model 'plugins))
  (string-append
   "# Plugins\n\n"
   "A plugin is a directory under `plugins/` with a `plugin.json` manifest "
   "(`id`, `name`, `version`, `description`, `entry`, and optionally `csp`) and an entry "
   "module. Plugins run in-process with platform privileges; placing one in the directory "
   "is the consent.\n\n"
   "## Loaded plugins\n\n"
   "**CSP** is the Content-Security-Policy its bundle pages are served under: `strict` is "
   "the default and the console's own posture (no inline script, this origin only), and "
   "`relaxed` is the escape hatch a manifest asks for with `\"csp\": \"relaxed\"` — the "
   "baseline policy every other response carries, which permits an inline `<script>`. "
   "`models` is the strict policy plus WebAssembly and the hosts an in-browser model runtime "
   "loads from (jsDelivr, Hugging Face, GitHub raw), named by the platform, never by the "
   "manifest. An operator reads it here because a page off the default is a deliberate "
   "narrowing of what this instance enforces on code it links to.\n\n"
   (table '("Plugin" "Version" "CSP" "Tools" "Workflows" "Routes" "Public routes" "Job kinds" "Formats" "Description")
          (for/list ([p (in-list plugins)])
            (list (string-append (hash-ref p 'name) " (" (code (hash-ref p 'id)) ")") (hash-ref p 'version)
                  ;; 0.13.0: which policy its pages are served under. Its own column
                  ;; rather than a marker, for the reason `public routes` has one —
                  ;; "relaxed" is a fact an operator should meet, not infer.
                  (let ([c (hash-ref p 'csp "strict")]) (if (equal? c "strict") c (code c)))
                  (let ([t (hash-ref p 'tools)]) (if (null? t) "—" (string-join (map code t) ", ")))
                  (let ([w (hash-ref p 'workflows)]) (if (null? w) "—" (string-join (map code w) ", ")))
                  (let ([r (hash-ref p 'routes '())]) (if (null? r) "—" (string-join (map code r) ", ")))
                  ;; G13: a route a stranger may call, kept in its own column
                  (let ([r (hash-ref p 'public_routes '())]) (if (null? r) "—" (string-join (map code r) ", ")))
                  (let ([k (hash-ref p 'job_kinds '())]) (if (null? k) "—" (string-join (map code k) ", ")))
                  (let ([x (hash-ref p 'extractors '())]) (if (null? x) "—" (string-join (map code x) ", ")))
                  (L (string-append "doc.plugin." (hash-ref p 'id)) (hash-ref p 'description)))))
   "\n## The seams a plugin may fill\n\n"
   "| Seam | How | Where it lands |\n|---|---|---|\n"
   "| Tools | `(provide tools)` — a list of `(name schema permission handler [agent?])`; the handler is `(conn principal args) -> result`, and the optional fifth element is `#f` for a tool only a workflow step should call | the same registry as built-ins: per-tool RBAC and per-team activation apply |\n"
   "| Workflows | `(provide workflows)` — specs from `define-workflow`, or `workflows/*.json` | validated like an API-published spec; materialized into a team on first lookup |\n"
   "| HTTP routes | `(provide routes)` — a list of `(method path permission handler [doc] [auth])`; the handler is `(conn principal args) -> jsexpr or response` with `args` = `{params, query, body, headers}`, and a route declared `'public` takes `(conn args)` instead | mounted at `/api/x/<plugin>/<path>`; authenticated by default with the permission checked first, or served with no credential at all when the route declares `'public` (G13). Listed in [api.md](api.md) |\n"
   "| Job kinds | `(provide init!)` calling `register-job-kind!`; the kind must be named `x.<plugin-id>.<name>` | the same queue as core kinds: per-team cap, quota admission, the org gate, cancel and the lease |\n"
   "| Formats | `(provide init!)` calling `register-extractor!` with a content type | the search index, `doc_text` and every workflow over them. Claiming a type the platform already reads REPLACES its reader — that is how a local OCR engine takes over `application/pdf` |\n"
   "| Anything else | `(provide init!)` — runs with full SDK access at load | e.g. `register-blob-store!` (the `rs3` local store), `register-onboarding!` (a beta funnel experience) |\n"
   "| A beta funnel bundle | a `landing/` directory, served PUBLICLY at `/beta/bundle/<id>/` | a Tier-B custom frontend over `window.Telemachus.beta`, for prospects who have no token. Served under the strict policy unless the manifest declares `\"csp\": \"relaxed\"` |\n"
   "| Authenticated screens | a `bundle/` directory, served at `/api/x/<id>/bundle/` | a bearer token is required and the response is `private, no-store`; served under the strict policy (no inline script), so its own code is a file in the bundle — `\"csp\": \"relaxed\"` is the escape hatch |\n\n"
   "See [sdk.md](sdk.md) for the authoring surfaces.\n"))

(define (render-sdk model L)
  (string-append
   "# SDK\n\n"
   "The authoring surfaces a plugin, a tool or a workflow is written against. The "
   "durable product is the contract: a second implementation targets the same specs, "
   "APIs and security model.\n\n"
   "## `define-tool`\n\n"
   "A tool is a declaration that expands to the OpenAI-compatible function schema the "
   "model sees. Parameters are required unless `#:optional`; `#:enum`, `#:items` and "
   "`#:items-of` (arrays of objects) are supported.\n\n"
   "```racket\n"
   "(define-tool doc_text\n"
   "  #:description \"Return the text of a repository document.\"\n"
   "  (object string #:description \"The repository object id\")\n"
   "  (version string #:optional #:description \"A specific version id\"))\n\n"
   "(register-tool! \"doc_text\" doc_text \"files:read\"\n"
   "                (lambda (conn principal args) ...))   ; -> a string or a jsexpr\n"
   "```\n\n"
   "The handler receives the database connection, the calling principal and the "
   "parsed arguments. It checks its own permission (`require-perm`) and meters its "
   "own AI spend (`tenant-quota-record!`); a result that is not a string is JSON-"
   "encoded at the agent boundary and kept as a value for a workflow step.\n\n"
   "## Artifact-shaped results\n\n"
   "A handler may return a string, a JSON value, or an **artifact** — a result that "
   "names a thing rather than carrying it:\n\n"
   "```racket\n"
   "(artifact #:kind \"document\" #:title (hash-ref o 'key) #:summary \"the filled form\"\n"
   "          #:content-type ct #:object-id (hash-ref o 'id) #:version-id (hash-ref o 'version_id)\n"
   "          #:extra (hasheq 'object_id (hash-ref o 'id)))   ; keys a workflow step may bind\n"
   "```\n\n"
   "Kinds are `document`, `table`, `text`, `link`, `image`. The model receives one "
   "line (`[document] inbox/acme.pdf.form.docx — the filled form (application/…) "
   "object_id=…`) instead of the payload; the console renders a card that opens the "
   "document or follows the link; a workflow step keeps the whole value, so "
   "`(out step result object_id)` binds as before. Every document-pipeline tool "
   "returns one.\n\n"
   "## `define-workflow`\n\n"
   "A workflow is a validated data spec; the macro emits it, and a JSON document "
   "posted to `POST /api/workflows` goes through the same validator. Unknown fields "
   "are rejected. Bindings are the frozen sublanguage: `(in name)`, `(out step path…)`, "
   "`(item path…)`, `(index)`, `(locale)`, `(run-id)`, `(team-id)`, `(user-id)`, "
   "and seven predicates for `choice`.\n\n"
   "```racket\n"
   "(define-workflow process-upload\n"
   "  #:input ([object_id string] [schema object] [template string] [locales array])\n"
   "  (step text   (tool doc_text #:object (in object_id)))\n"
   "  (step fields (tool doc_extract_fields #:text (out text result) #:schema (in schema)\n"
   "                                        #:object (in object_id) #:run (run-id) #:step \"fields\")\n"
   "               #:retry 1)\n"
   "  (step has_form (choice (empty (in template)) #:then translate_source #:else form))\n"
   "  ...)\n"
   "```\n\n"
   "Every step is a scheduler job: durability, cancellation, quota admission and "
   "the org gate are inherited. `map` fans out over a list, one job per item. "
   "The shipped workflows are in [workflows.md](workflows.md); the format is served "
   "at `GET /api/workflows/schema`.\n\n"
   "## The blob store\n\n"
   "`register-blob-store! name (hash 'put! 'get 'delete! 'stat)`. The store is "
   "handed a namespace (the org id) and a SHA-256 digest, never a principal — a "
   "backend has no authorization to get wrong. `TMACH_BLOB_STORE` selects one.\n\n"
   "## The knowledge-graph extraction source\n\n"
   "`register-extraction-source! name (hash 'list 'see 'version 'text ['window])`. A "
   "plugin that keeps its own documents lends them to the knowledge graph: they are "
   "enumerated, extracted, cited, drawn and forgotten as a repository document is, "
   "with one difference that follows from entities being team-scoped: a document "
   "several teams may read is extracted once for each of them, so each team sees its "
   "own facts and none can destroy another\'s. Four procedures rather than one because the costs differ — `see` is "
   "asked for each distinct document on a read and once more per relation on an "
   "entity read, `text` once per document and only when "
   "it is about to be sent to a model.\n\n"
   "`see` is the security boundary and is asked with the team the mention was RECORDED "
   "for, so a fact recorded for one team is unreachable from another whatever the "
   "source answers. Return `#f` rather than raising, and treat a `#f` team (an operator "
   "principal) as not readable. `version` must move when the text changes, because a "
   "version the source cannot name is a refusal. A document is read whole in windows of "
   "`window` characters up to a per-document limit, and `(kg-source-forget! conn name doc-id)` is what a delete "
   "calls, because a plugin\'s delete never reaches the repository\'s hook.\n\n"
   "## The onboarding provider\n\n"
   "`register-onboarding! name experience` contributes a beta funnel experience "
   "document (fields, copy, theme, judge prompt). The published one in the database "
   "wins over any registered default.\n\n"
   "## The browser SDK\n\n"
   "`/beta-sdk.js` exposes `window.Telemachus.beta` — `config()`, `challenge()`, "
   "`signup(fields)` — for a Tier-B bundle; a Tier-C template gets the same three "
   "endpoints over CORS from its sandboxed iframe.\n\n"
   "## Plugin routes\n\n"
   "A plugin may contribute authenticated HTTP endpoints — the API a Tier-B "
   "onboarding bundle or an app-specific console calls:\n\n"
   "```racket\n"
   "(define (word-count-route conn principal args)   ; args: {params, query, body, headers}\n"
   "  (define text (hash-ref (hash-ref args 'query) 'text #f))\n"
   "  (unless (string? text) (raise-user-error 'word_count \"text is required\"))   ; -> 400\n"
   "  (hasheq 'words (length (string-split text))))               ; -> 200 JSON\n\n"
   "(define (rename-route conn principal args)                     ; a response keeps control\n"
   "  (json-response (hasheq 'error \"conflict: stale revision\")       ; of the status and headers\n"
   "                 #:code 409\n"
   "                 #:headers (list (make-header #\"Retry-After\" #\"5\"))))\n\n"
   "(define routes\n"
   "  (list (list \"GET\" \"/word-count\" \"chat:use\" word-count-route \"Count the words in ?text=.\")\n"
   "        (list \"PATCH\" \"/rename\" \"chat:use\" rename-route \"Refuses a stale revision.\")))\n"
   "```\n\n"
   "The platform mounts it at `/api/x/<plugin-id>/word-count`, so a plugin can never "
   "shadow a core route. Every plugin route requires a bearer token; the named "
   "permission is checked through `can?` before the handler runs, exactly as a "
   "tool's is. A malformed entry fails the plugin's load.\n\n"
   "`args` carries the path params, the query, the parsed JSON body and the request "
   "headers, which are a hash of lowercase field name to string value with the first "
   "value kept when a field repeats. A handler that returns a response decides its own "
   "status, headers and media type, which is what a core handler already does. "
   "Anything else keeps the older contract: a jsexpr is a 200, a `raise-user-error` "
   "is a 400, and a value that is not JSON-shaped is stringified under `result`.\n\n"
   "## Plugin bundles\n\n"
   "A plugin serves its own screens from two directories, and the difference is "
   "who may read them:\n\n"
   "| Directory | Served at | Who |\n|---|---|---|\n"
   "| `landing/` | `/beta/bundle/<id>/` | anyone — the Tier-B onboarding funnel, a "
   "public page a prospect is linked to, cached `public, max-age=300` |\n"
   "| `bundle/` | `/api/x/<id>/bundle/` | a caller with a bearer token; "
   "`Cache-Control: private, no-store` and `Vary: Authorization`, so no shared "
   "cache ever holds one |\n\n"
   "`bundle/` is reserved by the platform under every plugin's prefix, and core "
   "routes match before plugin ones, so a plugin cannot take that path for "
   "something else. The path is resolved segment by segment against the *loaded* "
   "plugin's directory: it can never climb out of `bundle/` into the plugin's "
   "source, and it can never reach a directory nobody installed. The bundle is "
   "code — one copy for everyone; anything that varies by organisation comes from "
   "the plugin's own API routes, which see the principal and the org. Assets must "
   "ship in the bundle: the console's Content-Security-Policy is same-origin, so a "
   "CDN script or font is blocked.\n\n"
   "`plugins/example-tools/bundle/index.html` is the worked example — a screen "
   "that calls its own `/api/x/example-tools/word-count` route.\n\n"
   "## Job kinds\n\n"
   "A plugin may add background work of its own. `init!` runs at load with full "
   "SDK access, and that is the documented route:\n\n"
   "```racket\n"
   "(define (word-count-job conn principal payload)       ; -> a jsexpr result\n"
   "  (hasheq 'words (length (string-split (hash-ref payload 'text \"\")))))\n\n"
   "(define (init!)\n"
   "  (register-job-kind! \"x.example-tools.word-count\" word-count-job))\n"
   "```\n\n"
   "The name is **platform-fixed**: `x.<plugin-id>.<name>`, the same rule plugin "
   "routes follow, enforced while the plugin's `init!` runs — so a plugin can never "
   "take a core kind's name (`flow.step`, `infer.chat`) or another plugin's, and a "
   "violation fails that plugin's load rather than surfacing at claim time.\n\n"
   "A plugin kind is an ordinary job. It inherits everything the row carries, not "
   "anything from the plugin: the enqueuing team and user, the per-team concurrency "
   "cap and quota admission at claim, the org gate on whatever the handler touches, "
   "cancellation, and the lease that returns it to the queue if the worker dies. "
   "`enqueue-job!` submits one; `GET /api/jobs` lists it like any other.\n\n"
   "A **remote** kind (`#:remote? #t`) has no in-process handler — it is claimed by "
   "a pull executor over HTTP — and must carry `#:validate`, a procedure returning a "
   "string naming the problem or `#f`. It is the only thing standing between a "
   "worker's reply and the rest of the system, so it is required, not optional.\n\n"
   "## The route table\n\n"
   "`server/routes.rkt` declares every HTTP route with its permission, "
   "authentication, feature flag and one line of documentation; the server refuses "
   "to boot if the table and the handlers disagree. [api.md](api.md) is rendered "
   "from it.\n"))

(define (render-readme model)
  (string-append
   "# TMach reference\n\n"
   "Generated by `telemachus-docs` from the source of truth — do not edit by hand; "
   "`telemachus-docs check` fails CI on drift. Version " (hash-ref model 'version) ".\n\n"
   "| Page | What it documents |\n|---|---|\n"
   "| [tools.md](tools.md) | every tool: schema, permission, source |\n"
   "| [workflows.md](workflows.md) | the shipped workflow specs, step by step |\n"
   "| [permissions.md](permissions.md) | the permission catalog and the role matrix |\n"
   "| [api.md](api.md) | every HTTP route with auth, permission and feature flag |\n"
   "| [openapi.json](openapi.json) | the same routes as OpenAPI 3.1, for tooling — paths, parameters, auth and permissions, and no request or response schemas |\n"
   "| [plugins.md](plugins.md) | loaded plugins and the seams a plugin may fill |\n"
   "| [sdk.md](sdk.md) | the authoring surfaces |\n\n"
   "Prose is localizable: `strings.json` beside these pages is a JSON surface for "
   "`telemachus-localize`, so every description is a `doc.*` message the Localization "
   "Manager can translate; `telemachus-docs render --locale ja` writes `ja/`.\n"))

;; The index of a PLUGIN's reference. It says what the page set covers and, just
;; as importantly, what it does not: an integrator handed five pages should not
;; conclude the instance has no other routes.
(define (render-plugin-readme model)
  (define plugin (hash-ref model 'plugin #f))
  (define row (let ([hit (for/or ([p (in-list (hash-ref model 'plugins))])
                            (and (string=? (hash-ref p 'id) plugin) p))])
                (if hit hit (hasheq))))
  (string-append
   "# " (hash-ref row 'name plugin) " reference\n\n"
   "Generated by `telemachus-docs --plugin " plugin "` from the source of truth — do not "
   "edit by hand; `telemachus-docs check --plugin " plugin "` fails on drift. "
   "Plugin " (code plugin) " v" (hash-ref row 'version "?") ", on platform "
   (hash-ref model 'version) ".\n\n"
   "| Page | What it documents |\n|---|---|\n"
   "| [tools.md](tools.md) | the tools this plugin registers: schema, permission, agent visibility |\n"
   "| [workflows.md](workflows.md) | the workflow specs it ships, step by step |\n"
   "| [permissions.md](permissions.md) | the platform permissions its tools and routes name |\n"
   "| [api.md](api.md) | its HTTP routes, mounted under `/api/x/" plugin "/` |\n\n"
   "WHAT IS NOT HERE, said rather than implied: the instance's own reference — every "
   "route, every tool, the permission catalog and the plugin seams — is generated "
   "separately by `telemachus-docs render`, and `openapi.json`, `plugins.md` and "
   "`sdk.md` exist only there. The routes on these pages are this plugin's, not the "
   "instance's API.\n\n"
   (if (string=? (hash-ref row 'description "") "") ""
       (string-append (hash-ref row 'description) "\n\n"))))

(define (render-all model locale ldir)
  (define L (make-localizer locale ldir))
  (define plugin (hash-ref model 'plugin #f))
  (define pages
    (if plugin
        ;; A PLUGIN'S REFERENCE IS FIVE PAGES, not the instance's eight. The
        ;; three that are absent are absent on purpose: `openapi.json` describes
        ;; the instance's API (a partial one would invite a generator to treat a
        ;; plugin's routes as the whole of it), and `plugins.md`/`sdk.md` are the
        ;; platform's plugin system rather than facts about this plugin. The role
        ;; matrix goes with them — it is the instance's, and `render-permissions`
        ;; omits the section when the model carries no roles.
        (list (cons "README.md" (render-plugin-readme model))
              (cons "tools.md" (render-tools model L))
              (cons "workflows.md" (render-workflows model L))
              (cons "permissions.md" (render-permissions model L))
              (cons "api.md" (render-api model L)))
        (list (cons "README.md" (render-readme model))
              (cons "tools.md" (render-tools model L))
              (cons "workflows.md" (render-workflows model L))
              (cons "permissions.md" (render-permissions model L))
              (cons "api.md" (render-api model L))
              (cons "openapi.json" (render-openapi model L))
              (cons "plugins.md" (render-plugins model L))
              (cons "sdk.md" (render-sdk model L)))))
  ;; strings.json is the localize surface for everything the pages say, so a
  ;; plugin's copy of it carries exactly the `doc.*` keys its own pages use —
  ;; which is the set an integrator has to translate.
  (if (or (not locale) (string=? locale "en"))
      (append pages (list (cons "strings.json" (json-string (strings-of model)))))
      pages))

(define (write-pages pages dir)
  (make-directory* dir)
  (for ([pg (in-list pages)])
    (call-with-output-file (build-path dir (car pg)) (lambda (out) (write-string (cdr pg) out)) #:exists 'truncate)))

;; ---- subcommands ---------------------------------------------------------------------
(define (cmd-describe opts)
  (write-string (json-string (describe)) (current-output-port)))

(define (plugin-out-required plugin opts)
  (when plugin
    (define out (hash-ref opts 'out #f))
    (unless out
      (raise-user-error 'telemachus-docs
                        (string-append "--plugin ~a needs --out <dir>: docs/reference is the "
                                       "instance's own reference and is gated for drift, so a "
                                       "plugin's pages are written beside it, never over it")
                        plugin))
    ;; THE REFUSAL IS ABOUT THE DESTINATION, not only about naming one. `--out docs/reference`
    ;; satisfied the check above and wrote a plugin's pages over the instance's committed set,
    ;; which `check` then reports as missing pages for everybody — the header says "never over
    ;; it", so the command refuses the one directory that means "over it".
    (when (equal? (path->directory-path (simplify-path (path->complete-path (string->path out))))
                  (path->directory-path (simplify-path (path->complete-path (default-out)))))
      (raise-user-error 'telemachus-docs
                        (string-append "--out ~a is the instance's own reference: it is generated "
                                       "from the platform's tables and gated for drift, so "
                                       "--plugin~a is written beside it, never over it")
                        out plugin))))

(define (cmd-render opts)
  (define plugin (hash-ref opts 'plugin #f))
  (plugin-out-required plugin opts)
  (define model (describe #:plugin plugin))
  (define locale (hash-ref opts 'locale #f))
  (define out (let ([o (hash-ref opts 'out #f)]) (if o (string->path o) (default-out))))
  (define dir (if (and locale (not (string=? locale "en"))) (build-path out locale) out))
  (write-pages (render-all model locale (locales-dir opts)) dir)
  (printf "wrote ~a page(s) to ~a\n" (length (render-all model locale (locales-dir opts))) dir))

;; EVERY COMMITTED LOCALE, not just English. `check` rendered with the locale
;; hardcoded to #f, and `--locale` was parsed by the flag splitter and then
;; silently ignored here — so `check --locale ja` reported "8 page(s) match the
;; sources" with deliberate drift sitting in docs/reference/ja/api.md. That is
;; how the Japanese reference lost #110 r2's whole "Checked" column and two
;; plugins without anything failing, and it is why this was re-rendered by hand
;; in five separate slices.
;;
;; The locale list is DERIVED from the directories that are committed under
;; `out`, not from a list kept here or a flag CI has to remember: a translation
;; that exists is a translation that is gated, and a new one is covered the day
;; it is committed. Same rule as `available` locales being derived from the
;; catalogs on disk rather than stored.
(define (committed-locales out ldir)
  (cond
    [(not (directory-exists? out)) '()]
    [else
     (sort
      (for/list ([e (in-list (directory-list out))]
                 #:when (and (directory-exists? (build-path out e))
                             ;; a locale directory is one with a catalog behind it,
                             ;; so a stray folder under docs/reference is not
                             ;; mistaken for a language
                             (file-exists? (build-path ldir (string-append (path->string e) ".json")))))
        (path->string e))
      string<?)]))

(define (drifted pages dir)
  (for/list ([pg (in-list pages)]
             #:unless (let ([f (build-path dir (car pg))])
                        (and (file-exists? f) (string=? (file->string f) (cdr pg)))))
    (car pg)))

(define (cmd-check opts)
  (define plugin (hash-ref opts 'plugin #f))
  (plugin-out-required plugin opts)
  (define model (describe #:plugin plugin))
  (define out (let ([o (hash-ref opts 'out #f)]) (if o (string->path o) (default-out))))
  (define ldir (locales-dir opts))
  ;; `--locale xx` narrows to one; with none, every committed locale is checked
  (define only (hash-ref opts 'locale #f))
  (define locales
    (cond [(and only (not (string=? only "en"))) (list only)]
          [only '()]                                   ; --locale en: English alone
          [else (committed-locales out ldir)]))
  (define english (if (and only (not (string=? only "en"))) '() (list (cons #f out))))
  (define targets (append english (for/list ([l (in-list locales)]) (cons l (build-path out l)))))
  (define results
    (for/list ([t (in-list targets)])
      (define pages (render-all model (car t) ldir))
      (cons (cons (or (car t) "en") (length pages)) (drifted pages (cdr t)))))
  (define bad (filter (lambda (r) (pair? (cdr r))) results))
  (cond
    [(null? bad)
     (printf "telemachus-docs: ~a match the sources\n"
             (string-join (for/list ([r (in-list results)])
                            (format "~a page(s) in ~a" (cdar r) (caar r)))
                          ", "))]
    [else
     (eprintf "telemachus-docs: DRIFT — regenerate with `racket cli/telemachus-docs.rkt render`:\n")
     (for ([r (in-list bad)])
       (define loc (caar r))
       (eprintf "  ~a: ~a\n" loc (string-join (cdr r) " "))
       (unless (string=? loc "en")
         (eprintf "    racket cli/telemachus-docs.rkt render --locale ~a\n" loc)))
     (exit 1)]))

(module+ main
  (define args (vector->list (current-command-line-arguments)))
  (when (null? args) (usage))
  (define-values (pos opts) (split-flags (cdr args)))
  ;; A REFUSAL IS ONE LINE AND A NON-ZERO EXIT, not a Racket backtrace: the two
  ;; refusals here are "no such plugin" and "--plugin needs --out", and a reader
  ;; who mistyped an id should be told which ids exist. `raise-user-error`
  ;; prefixes the message with this tool's own name, so it is printed as it is.
  (with-handlers ([exn:fail:user?
                   (lambda (e) (eprintf "~a\n" (exn-message e)) (exit 1))])
    (case (car args)
      [("describe") (cmd-describe opts)]
      [("render") (cmd-render opts)]
      [("check") (cmd-check opts)]
      [else (usage)])))
