#lang racket/base

;; server/shapes.rkt — the JSON a route takes and answers, written briefly (#227).
;;
;;   (shape "title:string tags?:[string] note:string|null author:User")
;;
;; is an object with those fields. `?` marks a field that may be absent, `|` separates
;; alternatives, `[…]` is a list and a capitalised name is one of SHAPES below. A field
;; with no type is a string. The rest arguments are (name text) pairs that explain a
;; field: `(shape "visibility?" 'visibility "Who can see it")`.
;;
;; The result is JSON Schema in the subset domain/tools/jsonschema.rkt checks, plus
;; `$ref` for a named shape. `shape-problems` follows the references.
;;
;; EVERY SHAPE IS OPEN: a field nobody listed is allowed, so adding one to an answer is
;; not a lie in the description, and a caller sending an extra field is not refused.
;;
;; WHAT KEEPS AN ANSWER'S SHAPE TRUE is that the test suites run the server with
;; TMACH_CHECK_RESPONSES set, and it then refuses to send an answer that contradicts
;; what its route declares (server/main.rkt).

(require racket/list racket/string "../domain/tools/jsonschema.rkt")
(provide shape SHAPES shape-refs shape-problems)

(define (ref name) (hasheq '$ref (string-append "#/components/schemas/" name)))
(define (named? t) (char-upper-case? (string-ref t 0)))

(define TYPES '("string" "integer" "number" "boolean" "object" "array" "null"))
(define (type->schema t)
  (cond
    [(regexp-match #rx"^\\[(.*)\\]$" t) => (lambda (m) (hasheq 'type "array" 'items (alternatives (cadr m))))]
    [(named? t) (ref t)]
    [(string=? t "object") (hasheq 'type "object" 'additionalProperties #t)]
    [(string=? t "any") (hasheq 'type TYPES 'additionalProperties #t)]
    [(member t TYPES) (hasheq 'type t)]
    [else (error 'shape "no such type: ~a" t)]))

;; `a|b`: plain types become one type list; anything else is an anyOf
(define (alternatives t)
  (define alts (string-split t "|"))
  (cond
    [(null? (cdr alts)) (type->schema t)]
    [(andmap (lambda (a) (and (member a TYPES) (not (member a '("object" "array"))))) alts) (hasheq 'type alts)]
    [else (hasheq 'anyOf (map type->schema alts))]))

(define (shape spec . about)
  (define texts (let loop ([a about]) (if (null? a) (hasheq) (hash-set (loop (cddr a)) (car a) (cadr a)))))
  (define-values (props req)
    (for/fold ([props (hasheq)] [req '()]) ([f (in-list (string-split spec))])
      (define m (or (regexp-match #px"^([A-Za-z0-9_]+)([?]?)(?::(.+))?$" f) (error 'shape "cannot read ~s" f)))
      (define name (string->symbol (cadr m)))
      (define sch (alternatives (or (cadddr m) "string")))
      (values (hash-set props name (if (hash-ref texts name #f) (hash-set sch 'description (hash-ref texts name)) sch))
              (if (string=? (caddr m) "?") req (cons (cadr m) req)))))
  (for ([k (in-hash-keys texts)]) (unless (hash-has-key? props k) (error 'shape "~a is explained and is not a field" k)))
  (hasheq 'type "object" 'properties props 'required (reverse req) 'additionalProperties #t))

;; ---- the named ones: what several routes answer with -----------------------------------
(define SHAPES
  (hash
   "Note" (shape "id title body format visibility tags:[string] template:boolean owner_user_id team_id created_at updated_at"
                 'format "markdown or org" 'visibility "private, team or shared")
   "NoteLink" (shape "target label broken:boolean reason?:string|null note_id? title? kind? key? object_id? source_id? url?")
   "Citation" (shape "note_id title label")
   "Document" (shape "id key title content visibility owner_user_id team_id created_at updated_at")
   "File" (shape "id key filename content_type size:integer version:integer digest visibility owner_user_id:string|null attributes:object created_at updated_at versions?:[FileVersion]"
                 'digest "SHA-256 of the bytes" 'version "Counts up each time the same key is written"
                 'attributes "The fields this team defined, by name")
   "FileVersion" (shape "id version:integer current:boolean filename content_type size:integer digest created_by:string|null created_at")
   "Folders" (shape "prefix prefixes:[Folder] truncated:boolean")
   "Folder" (shape "name prefix")
   "Grant" (shape "principal_type principal_id name:string|null capability permissions:[string] expires_at:string|null expired:boolean granted_by:string|null created_at"
                  'capability "view, edit or manage")
   "Annotation" (shape "id object_id version_id kind body:string|null page:integer|null bbox:[number]|null start:integer|null end:integer|null stale:boolean author_user_id review_id:string|null created_epoch:integer updated_epoch:integer|null"
                       'stale "It was drawn on an earlier version of the file")
   "SearchHit" (shape "type id title snippet key? object_id? score?:number start?:integer end?:integer"
                      'type "note, document, file, entity, translation or passage")
   "Upload" (shape "upload_id key content_type visibility:string|null bytes:integer parts:[object] max_parts:integer max_part_bytes:integer")
   "Job" (shape "id kind status priority:integer attempt:integer parent_job_id:string|null executor:string|null executor_id:string|null progress:object|null result:any error:string|null waiting?:object created_at started_at:string|null finished_at:string|null created_epoch:integer|null started_epoch:integer|null finished_epoch:integer|null purged_at:integer|null"
                'status "queued, running, canceling, done, error or canceled"
                'waiting "Why a queued job has not started, when something is holding it"
                'progress "{done, total} for a kind that reports it")
   "Run" (shape "id slug status input:object output:any error:string|null cursor:object steps:[RunStep] steps_used:integer def_id team_id user_id created_at started_at:string|null finished_at:string|null"
                'status "running, waiting (for a person), done, error or canceled")
   "RunStep" (shape "id run_id step_id seq:integer status attempt:integer parent_id:string|null job_id:string|null input:any output:any error:string|null started_at:string|null finished_at:string|null")
   "Workflow" (shape "id slug name description:string|null version:integer status source created_by:string|null team_id created_at")
   "Trigger" (shape "id workflow_slug match_prefix match_types match_attrs:object input:object enabled:boolean fire_on_derived:boolean created_by team_id created_at updated_at")
   "Schedule" (shape "id name:string|null kind cadence interval_seconds:integer|null at_minute:integer|null days_of_week:string|null timezone:string|null payload:object priority:integer requirements:object paused:boolean next_run_epoch:integer last_run_epoch:integer|null fired:integer skipped:integer created_by created_epoch:integer team_id")
   "Review" (shape "id status verdict?:string|null run_id:string|null step_id:string|null subject:any instructions checklist:[object] answers:object rationale:string|null four_eyes:boolean requested_by:string|null decided_by:string|null requested_ms:integer decided_ms:integer|null"
                   'status "pending, decided or canceled" 'verdict "approve, revise or reject, once decided")
   "Entity" (shape "id name type description:string|null mention_count:integer relation_count:integer first_seen_at team_id")
   "Bookmark" (shape "id url url_canon title:string|null note:string|null archived:boolean object_id:string|null object_key:string|null fetched_epoch:integer|null last_status:integer|null last_error:string|null fetches:integer active:boolean user_id created_by created_epoch:integer team_id")
   "Budget" (shape "dimension used:integer limit:integer|null remaining:integer|null window:string|null resets_at:integer|null"
                   'limit "null means no limit is set" 'resets_at "Seconds since 1970")
   "Tool" (shape "name source permission:string|null enabled:boolean agent:boolean" 'agent "Whether the AI agent may be offered it")
   "Token" (shape "id name:string|null kind prefix scopes:[string] status expires_at:string|null last_used_at:string|null created_at")
   "Member" (shape "user_id username role email_verified:boolean email_pending:boolean")
   "McpServer" (shape "name status tools:[string] error? url? kind? source? has_token?:boolean chosen_by? timeout?:integer missing?:[string] available?:[object]"
                      'status "connected, down, failed or off")
   "Room" (shape "limit:integer mcp_tools:integer other_tools:integer")
   "Webhook" (shape "id url events description:string|null active:boolean created_by created_epoch:integer team_id")
   "Delivery" (shape "id webhook_id event status attempts:integer last_status_code:integer|null last_error:string|null last_latency_ms:integer|null created_epoch:integer delivered_epoch:integer|null next_attempt_epoch:integer|null")
   "Glossary" (shape "id term translation target_lang")
   "Feature" (shape "feature enabled:boolean disabled_by?")
   ;; one from executors.json has no row, so only what the file says about it
   "Executor" (shape "name source model:string|null url:string|null capabilities:object id? mode? status? worker_state?:string|null admin_state? created_by?:string|null org_id?:string|null last_seen_at?:integer|null"
                     'source "db, or config for one from the config file, which has no `id` or `status`"
                     'status "active, stale, never-seen or retired" 'worker_state "What the host last said: ready, busy or paused")))

;; ---- references ------------------------------------------------------------------------
(define (ref-name s) (let ([r (hash-ref s '$ref #f)]) (and r (last (string-split r "/")))))
(define (children s)
  (append (if (hash-ref s 'items #f) (list (hash-ref s 'items)) '())
          (hash-ref s 'anyOf '())
          (hash-values (hash-ref s 'properties (hasheq)))))

;; every named shape this one reaches, itself through others, sorted
(define (shape-refs s)
  (let loop ([todo (list s)] [seen '()])
    (cond
      [(null? todo) (sort seen string<?)]
      [else
       (define n (ref-name (car todo)))
       (cond
         [(and n (member n seen)) (loop (cdr todo) seen)]
         [n (loop (cons (hash-ref SHAPES n (lambda () (error 'shape "no shape called ~a" n))) (cdr todo)) (cons n seen))]
         [else (loop (append (children (car todo)) (cdr todo)) seen)])])))

;; -> (listof string), each naming a path. jsonschema.rkt knows neither `$ref` nor
;; `anyOf`, so those are settled here and it is asked about one level at a time.
(define (shape-problems s v [path "$"])
  (define n (ref-name s))
  (cond
    [n (shape-problems (hash-ref SHAPES n) v path)]
    [(hash-ref s 'anyOf #f)
     => (lambda (alts)
          (define tries (for/list ([a (in-list alts)]) (shape-problems a v path)))
          (if (ormap null? tries) '()
              ;; the alternative that got furthest in is the one that was meant
              (argmax (lambda (ps) (apply max (map string-length ps))) tries)))]
    [else
     (define props (hash-ref s 'properties (hasheq)))
     ;; a CLOSED object names what it refuses here, where its fields are known
     (define closed? (and (hash-ref s 'properties #f) (not (hash-ref s 'additionalProperties #f))))
     (define flat
       (let ([f (for/fold ([f s]) ([k '(properties items description)]) (hash-remove f k))])
         (if (hash-ref s 'properties #f) (hash-set f 'additionalProperties #t) f)))
     (append
      (map (lambda (p) (string-append path (substring p 1))) (validate-json flat v))
      (if (hash? v)
          (append
           (append* (for/list ([(k sub) (in-hash props)] #:when (hash-has-key? v k))
                      (shape-problems sub (hash-ref v k) (format "~a.~a" path k))))
           (if closed?
               (for/list ([k (in-hash-keys v)] #:unless (hash-has-key? props k)) (format "~a: unexpected field '~a'" path k))
               '()))
          '())
      (if (and (list? v) (hash-ref s 'items #f))
          (append* (for/list ([x (in-list v)] [i (in-naturals)])
                     (shape-problems (hash-ref s 'items) x (format "~a[~a]" path i))))
          '()))]))
