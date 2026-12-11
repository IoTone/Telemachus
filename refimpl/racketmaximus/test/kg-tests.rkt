#lang racket/base

;; test/kg-tests.rkt — slice 61: the knowledge graph.
;;   raco test test/kg-tests.rkt
;;
;; What this has to prove:
;;   1. the MENTION RULE (KG-3): a fact is visible iff one of its mentions is on a
;;      document the caller can read, and a private document's snippet stays private
;;   2. extraction is REFUSED unless it validates — a snippet that is not verbatim,
;;      a relation to an entity not in the reply, a nameless entity
;;   3. a new version supersedes; deleting a document forgets its facts; orphans are pruned
;;   4. the whole pipeline through the engine: index -> index-knowledge -> search/query
;;   5. dedup by (type, normalized name)

(require rackunit db-kit/portable
         racket/port racket/string racket/file racket/list
         json
         db-kit/migrate
         "../domain/db/migrations.rkt"
         "db-fixture.rkt"
         "../domain/authz/authz.rkt"
         "../domain/repo/blobs.rkt"
         "../domain/repo/repo.rkt"
         "../domain/repo/extract.rkt"
         "../domain/repo/doc-tools.rkt"          ; current-doc-chat
         (only-in "../domain/repo/index-tools.rkt")   ; registers the indexing tools
         "../domain/kg/kg.rkt"
         "../domain/kg/kg-tools.rkt"
         "../domain/kg/guidance.rkt"
         "../domain/apps/search.rkt"
         "../domain/agent/registry.rkt"
         "../domain/agent/tools.rkt"
         "../domain/sched/scheduler.rkt"
         "../domain/flow/run.rkt"
         (prefix-in indexer: "../plugins/doc-indexer/main.rkt")
         (prefix-in kgp: "../plugins/knowledge-graph/main.rkt"))

(define BLOB-ROOT (make-temporary-file "telemachus-kg-blobs-~a" 'directory))
(current-blob-root BLOB-ROOT)

(define (fresh)
  (define conn (fresh-db #:migrate? #f))
  (migrate! conn all-migrations)
  conn)
(define (drain! conn [limit 300])
  (let loop ([n 0]) (when (and (< n limit) (process-one! conn)) (loop (add1 n)))))

(test-case "normalization: names dedup across case, whitespace and suffixes; predicates snake"
  (check-equal? (normalize-name "  Acme   Robotics Inc. ") "acme robotics")
  (check-equal? (normalize-name "ACME ROBOTICS") "acme robotics")
  (check-equal? (normalize-name "Inc") "inc" "a lone suffix is a name, not a suffix")
  (check-equal? (normalize-predicate "Works At") "works_at")
  (check-equal? (normalize-predicate " customer-of ") "customer_of"))

(define TEXT "Acme Robotics hired Ada Lovelace as chief engineer in 2026. Acme Robotics is a customer of Globex Media.")

(define (extraction #:entities [ents #f] #:relations [rels #f])
  (hasheq 'entities (or ents (list (hasheq 'type "organization" 'name "Acme Robotics" 'description "a robotics company" 'snippet "Acme Robotics hired Ada Lovelace")
                                   (hasheq 'type "person" 'name "Ada Lovelace" 'description "" 'snippet "Ada Lovelace as chief engineer")
                                   (hasheq 'type "organization" 'name "Globex Media" 'description "" 'snippet "customer of Globex Media")))
          'relations (or rels (list (hasheq 'subject "Ada Lovelace" 'predicate "works_at" 'object "Acme Robotics" 'snippet "hired Ada Lovelace as chief engineer")
                                    (hasheq 'subject "Acme Robotics" 'predicate "customer_of" 'object "Globex Media" 'snippet "is a customer of Globex Media")))))

(test-case "validation refuses what does not validate, and provenance is the snippet"
  (check-equal? (validate-extraction (extraction) TEXT) '())
  (check-match (validate-extraction "nope" TEXT) (list _))
  (check-match (validate-extraction (extraction #:entities (list (hasheq 'type "person" 'name "" 'snippet "Ada"))) TEXT)
               (list (regexp #rx"no name") _ ...))
  (check-match (validate-extraction (extraction #:entities (list (hasheq 'type "person" 'name "Ada Lovelace" 'snippet "Ada was hired in 2025"))) TEXT)
               (list (regexp #rx"not verbatim") _ ...))
  (check-match (validate-extraction (extraction #:relations (list (hasheq 'subject "Ada Lovelace" 'predicate "works_at" 'object "Initech" 'snippet "Acme Robotics"))) TEXT)
               (list (regexp #rx"object \"Initech\" is not an entity")))
  (check-match (validate-extraction (hasheq 'relations '()) TEXT) (list (regexp #rx"entities must be an array")))
  ;; through the model seam: a reply wrapped in prose still parses; garbage is refused
  (let-values ([(x tokens) (extract-knowledge TEXT #:chat (lambda (p #:system [s #f]) (values (string-append "Sure:\n" (jsexpr->string (extraction))) 9)))])
    (check-equal? (length (hash-ref x 'entities)) 3)
    (check-equal? tokens 9))
  (check-exn #rx"extraction refused" (lambda () (extract-knowledge TEXT #:chat (lambda (p #:system [s #f]) (values "I found nothing" 1)))))
  (check-exn #rx"extraction refused: .*not verbatim"
             (lambda () (extract-knowledge TEXT #:chat (lambda (p #:system [s #f])
                                                          (values (jsexpr->string (extraction #:entities (list (hasheq 'type "person" 'name "Ada Lovelace" 'snippet "made up"))
                                                                                              #:relations '())) 1)))))
  ;; with relations whose snippets ARE verbatim, their ends are rescued from the text (RG-38), so
  ;; the same bad entity no longer costs the document its graph
  (let-values ([(x _t) (extract-knowledge TEXT #:chat (lambda (p #:system [s #f])
                                                       (values (jsexpr->string (extraction #:entities (list (hasheq 'type "person" 'name "Ada Lovelace" 'snippet "made up")))) 1)))])
    (check-equal? (length (hash-ref x 'relations)) 2)
    (check-equal? (hash-ref x 'rescued) 3))
  (check-exn #rx"no model configured" (lambda () (extract-knowledge TEXT))))

(test-case "the mention rule, supersession, forgetting, dedup"
  (define conn (fresh))
  (define-values (uid tid) (bootstrap! conn #:username "alice"))
  (define alice (user-principal conn uid tid))
  (define bob-id (create-user! conn #:username "bob" #:password "pw-fixture-1"))
  (add-member! conn #:user bob-id #:team tid #:role "member")
  (define bob (user-principal conn bob-id tid))
  (define (up! p key text #:vis [vis "team"])
    (repo-put! conn p #:key key #:port (open-input-bytes (string->bytes/utf-8 text)) #:content-type "text/plain" #:filename key #:visibility vis))

  ;; a PRIVATE memo (alice's) and a TEAM report both mention Acme; only the memo mentions the salary
  (define memo (up! alice "hr/memo.txt" "Acme Robotics pays Ada Lovelace 90000." #:vis "private"))
  (define report (up! alice "reports/q3.txt" TEXT))
  (kg-upsert! conn tid (hash-ref memo 'id) (hash-ref memo 'version_id)
              (hasheq 'entities (list (hasheq 'type "organization" 'name "ACME robotics inc" 'snippet "Acme Robotics pays")
                                      (hasheq 'type "person" 'name "Ada Lovelace" 'snippet "Ada Lovelace 90000")
                                      (hasheq 'type "concept" 'name "Salary band" 'snippet "pays Ada Lovelace 90000"))
                      'relations (list (hasheq 'subject "Ada Lovelace" 'predicate "paid_by" 'object "ACME robotics inc" 'snippet "pays Ada Lovelace"))))
  (kg-upsert! conn tid (hash-ref report 'id) (hash-ref report 'version_id) (extraction))

  ;; dedup: "ACME robotics inc" and "Acme Robotics" are ONE organization
  (define acme (kg-find conn alice "acme"))
  (check-equal? (length acme) 1 "one Acme, whatever the spelling")
  (check-equal? (hash-ref (car acme) 'name) "ACME robotics inc" "the first spelling seen is the display name")
  (check-equal? (hash-ref (car acme) 'mention_count) 2)
  (define acme-id (hash-ref (car acme) 'id))

  ;; alice sees both mentions; bob sees only the report's (KG-3, per row)
  (define ea (kg-entity conn alice acme-id))
  (define eb (kg-entity conn bob acme-id))
  (check-equal? (length (hash-ref ea 'mentions)) 2)
  (check-equal? (length (hash-ref eb 'mentions)) 1 "bob does not see the private memo's mention")
  (check-equal? (hash-ref (car (hash-ref eb 'mentions)) 'key) "reports/q3.txt")
  ;; the relation asserted ONLY by the memo is invisible to bob; the report's relations are not
  (check-equal? (sort (map (lambda (r) (hash-ref r 'predicate)) (hash-ref ea 'relations)) string<?) '("customer_of" "paid_by" "works_at"))
  (check-equal? (sort (map (lambda (r) (hash-ref r 'predicate)) (hash-ref eb 'relations)) string<?) '("customer_of" "works_at")
                "a relation stated only in a private document is not shown to a colleague")
  ;; an entity mentioned ONLY in the private memo does not exist for bob
  (define salary (kg-find conn alice "salary"))
  (check-equal? (length salary) 1)
  (check-false (kg-entity conn bob (hash-ref (car salary) 'id)) "no readable mention — as if it were not there")
  (check-equal? (kg-find conn bob "salary") '())
  ;; search surfaces entities under the same rule
  (check-true (for/or ([h (in-list (search-all conn bob "acme"))]) (equal? (hash-ref h 'type) "entity")))
  (check-false (for/or ([h (in-list (search-all conn bob "salary"))]) (equal? (hash-ref h 'type) "entity")))
  (check-true (for/or ([h (in-list (search-all conn alice "salary"))]) (equal? (hash-ref h 'type) "entity")))

  ;; the neighbourhood, with citations
  (define hood (kg-neighbourhood conn bob acme-id #:hops 1))
  (check-equal? (sort (map (lambda (e) (hash-ref e 'name)) hood) string<?) '("ACME robotics inc" "Ada Lovelace" "Globex Media"))
  (define q ((tool-handler (tool-by-name "kg_query")) conn bob (hasheq 'name "acme robotics" 'hops 1)))
  (check-true (regexp-match? #rx"Ada Lovelace works_at ACME robotics inc  \\[reports/q3.txt\\]" q) "the agent's answer cites the document")
  (check-false (regexp-match? #rx"paid_by" q) "…and never a fact bob cannot read")
  (check-true (regexp-match? #rx"Nothing in the team's documents mentions" ((tool-handler (tool-by-name "kg_query")) conn bob (hasheq 'name "zeppelin"))))

  ;; a new VERSION supersedes: the report no longer mentions Globex
  (define report2 (up! alice "reports/q3.txt" "Acme Robotics hired Ada Lovelace as chief engineer."))
  (kg-upsert! conn tid (hash-ref report2 'id) (hash-ref report2 'version_id)
              (hasheq 'entities (list (hasheq 'type "organization" 'name "Acme Robotics" 'snippet "Acme Robotics hired")
                                      (hasheq 'type "person" 'name "Ada Lovelace" 'snippet "Ada Lovelace as chief engineer"))
                      'relations (list (hasheq 'subject "Ada Lovelace" 'predicate "works_at" 'object "Acme Robotics" 'snippet "hired Ada Lovelace"))))
  (check-equal? (kg-find conn alice "globex") '() "an entity the current documents no longer mention is pruned")
  (check-equal? (sort (map (lambda (r) (hash-ref r 'predicate)) (hash-ref (kg-entity conn alice acme-id) 'relations)) string<?)
                '("paid_by" "works_at"))
  ;; unextracted: the report's new version has no repo_text yet, so it is not listed; index it and it is
  (check-equal? (kg-list-unextracted conn alice) '())
  (repo-text-upsert! conn (hash-ref report2 'id) (hash-ref report2 'version_id) "fresh text")
  (check-equal? (kg-list-unextracted conn alice) '() "already extracted for this version")
  (define third (up! alice "notes/third.txt" "Initech ships widgets."))
  (repo-text-upsert! conn (hash-ref third 'id) (hash-ref third 'version_id) "Initech ships widgets.")
  (check-equal? (kg-list-unextracted conn alice) (list (hash-ref third 'id)) "indexed but not extracted")

  ;; deleting the memo forgets its facts: the salary band goes, the paid_by relation goes, Acme stays
  (repo-delete! conn alice (hash-ref memo 'id))
  (check-equal? (kg-find conn alice "salary") '())
  (check-equal? (map (lambda (r) (hash-ref r 'predicate)) (hash-ref (kg-entity conn alice acme-id) 'relations)) '("works_at"))
  (check-equal? (length (hash-ref (kg-entity conn alice acme-id) 'mentions)) 1)
  (disconnect conn))

(test-case "the pipeline: index-documents, then index-knowledge through the engine, with a scripted model"
  (define conn (fresh))
  (define-values (uid tid) (bootstrap! conn #:username "alice"))
  (define alice (user-principal conn uid tid))
  (register-plugin-workflow! "doc-indexer" (car indexer:workflows))
  (register-plugin-workflow! "knowledge-graph" (car kgp:workflows))
  (repo-put! conn alice #:key "reports/q3.md" #:port (open-input-bytes (string->bytes/utf-8 TEXT)) #:content-type "text/markdown" #:filename "q3.md")
  (repo-put! conn alice #:key "img/logo.png" #:port (open-input-bytes #"\x89PNG") #:content-type "image/png" #:filename "logo.png")
  (define calls (box 0))
  (define (chat prompt #:system [sys #f])
    (set-box! calls (add1 (unbox calls)))
    (values (jsexpr->string (extraction)) 21))
  ;; nothing to extract before indexing: kg_extract needs repo_text
  (define kgdef (flow-def-by-slug conn alice "index-knowledge"))
  (check-true (and kgdef #t))
  (define r0 (parameterize ([current-doc-chat chat]) (define r (flow-run-start! conn alice kgdef)) (drain! conn) (flow-run-get conn alice (hash-ref r 'id))))
  (check-equal? (hash-ref r0 'status) "done")
  (check-equal? (unbox calls) 0 "unindexed documents are not even attempted")
  ;; index, then extract
  (define idx (flow-run-start! conn alice (flow-def-by-slug conn alice "index-documents")))
  (drain! conn)
  (define r1 (parameterize ([current-doc-chat chat]) (define r (flow-run-start! conn alice kgdef)) (drain! conn) (flow-run-get conn alice (hash-ref r 'id))))
  (check-equal? (hash-ref r1 'status) "done" (format "(error: ~a)" (hash-ref r1 'error)))
  (check-equal? (unbox calls) 1 "one model call for the one text document; the image never reached the model")
  (check-equal? (length (kg-find conn alice "")) 3 "three entities")
  (check-equal? (hash-ref (kg-stats conn alice) 'relations) 2)
  ;; idempotent: a second run finds nothing
  (define r2 (parameterize ([current-doc-chat chat]) (define r (flow-run-start! conn alice kgdef)) (drain! conn) (flow-run-get conn alice (hash-ref r 'id))))
  (check-equal? (hash-ref r2 'status) "done")
  (check-equal? (unbox calls) 1 "nothing new, no model call")
  ;; a reply that cannot be read fails the step (after one retry) and stores nothing for that document
  (repo-put! conn alice #:key "reports/q4.md" #:port (open-input-bytes #"Q4: Initech bought Acme.") #:content-type "text/markdown" #:filename "q4.md")
  (flow-run-start! conn alice (flow-def-by-slug conn alice "index-documents")) (drain! conn)
  (define bad-calls (box 0))
  (define r3 (parameterize ([current-doc-chat (lambda (p #:system [s #f]) (set-box! bad-calls (add1 (unbox bad-calls))) (values "I could not read that document" 1))])
               (define r (flow-run-start! conn alice kgdef)) (drain! conn) (flow-run-get conn alice (hash-ref r 'id))))
  (check-equal? (hash-ref r3 'status) "error")
  (check-true (regexp-match? #rx"not a JSON object" (hash-ref r3 'error)))
  (check-equal? (unbox bad-calls) 2 "retried once")
  (check-equal? (kg-find conn alice "initech") '() "nothing was stored from the refused reply")
  ;; RG-37: a readable reply from which nothing passes is an ANSWER about this version. The
  ;; document is marked, the run succeeds, and the next run does not call the model for it.
  (define none-calls (box 0))
  (define (none-pass p #:system [s #f])
    (set-box! none-calls (add1 (unbox none-calls)))
    (values "{\"entities\":[{\"type\":\"organization\",\"name\":\"Initech\",\"snippet\":\"never said\"}],\"relations\":[]}" 1))
  (define r4 (parameterize ([current-doc-chat none-pass])
               (define r (flow-run-start! conn alice kgdef)) (drain! conn) (flow-run-get conn alice (hash-ref r 'id))))
  (check-equal? (hash-ref r4 'status) "done" "nothing passing is not a failed run")
  (check-equal? (unbox none-calls) 1 "one call, no retry")
  (check-equal? (kg-find conn alice "initech") '() "and nothing entered the graph")
  (define r5 (parameterize ([current-doc-chat none-pass])
               (define r (flow-run-start! conn alice kgdef)) (drain! conn) (flow-run-get conn alice (hash-ref r 'id))))
  (check-equal? (hash-ref r5 'status) "done")
  (check-equal? (unbox none-calls) 1 "the document is not offered again, so the drain ends")
  (disconnect conn))

;; ---- #235 / #234: what the lister must NOT offer -----------------------------
;;
;; Both defects had already been found and fixed once in the sibling lister, and
;; neither fix reached this one. `repo-readable?` was added by #189 step 4 as "the
;; ONE predicate both listers ask"; CLS-26 settled that a derived document is
;; never listed. This is the third lister.

(test-case "#235: a colleague's PRIVATE document is never listed into a run that cannot read it"
  (define conn (fresh))
  (define-values (uid tid) (bootstrap! conn #:username "alice"))
  (define alice (user-principal conn uid tid))
  (define bob-id (create-user! conn #:username "bob" #:password "pw-fixture-1"))
  (add-member! conn #:user bob-id #:team tid #:role "member")
  (define bob (user-principal conn bob-id tid))
  (define (up! p key text #:vis [vis "team"])
    (define o (repo-put! conn p #:key key #:port (open-input-bytes (string->bytes/utf-8 text))
                         #:content-type "text/plain" #:filename key #:visibility vis))
    (repo-text-upsert! conn (hash-ref o 'id) (hash-ref o 'version_id) text)
    o)

  ;; THE ORDER IS THE WHOLE TEST. The lister offers only what is UNEXTRACTED, so
  ;; a private document that existed before an earlier run has already stopped
  ;; being listed and the fault is invisible — which is why the first instance of
  ;; this took a slice to find, and why the second one did too. The private
  ;; document has to be created AFTER a run, or the case passes for the wrong
  ;; reason. ("Exactly-once hides every later mistake", in a lister.)
  (define shared (up! alice "reports/shared.txt" "Acme Robotics ships widgets."))
  (check-equal? (kg-list-unextracted conn bob) (list (hash-ref shared 'id))
                "bob can read the team document, so it IS listed")
  (kg-mark-extracted! conn tid (hash-ref shared 'id) (hash-ref shared 'version_id) 1 0)
  (check-equal? (kg-list-unextracted conn bob) '() "…and drops out once extracted")

  ;; NOW alice adds something only she can read
  (define secret (up! alice "hr/secret.txt" "Ada Lovelace earns 90000." #:vis "private"))
  (check-equal? (kg-list-unextracted conn alice) (list (hash-ref secret 'id))
                "its owner is offered it")
  (check-equal? (kg-list-unextracted conn bob) '()
                "…and bob is not — the run completes over what he can read")
  ;; and the consequence the report was actually about: handed the id, the tool
  ;; refuses, which failed the step and the whole run
  (check-exn exn:fail:forbidden?
             (lambda () (repo-get conn bob (hash-ref secret 'id)))
             "the id would have reached a tool that cannot read it")
  (disconnect conn))

(test-case "#234: the pipeline's OWN output is never listed (CLS-26's rule, third asker)"
  (define conn (fresh))
  (define-values (uid tid) (bootstrap! conn #:username "alice"))
  (define alice (user-principal conn uid tid))
  (define (up! key text) (repo-put! conn alice #:key key
                                    #:port (open-input-bytes (string->bytes/utf-8 text))
                                    #:content-type "text/plain" #:filename key))
  (define src (up! "inbox/invoice.txt" "Acme Robotics invoiced 1200 USD."))
  (repo-text-upsert! conn (hash-ref src 'id) (hash-ref src 'version_id) "Acme Robotics invoiced 1200 USD.")

  ;; the shape measured on the demo: nine of thirteen documents were outputs, and
  ;; the "entities" came out of the renderer's own boilerplate
  (define form (up! "inbox/invoice.txt.form.md" "Produced by the TMach document pipeline. Total: 1200 USD."))
  (repo-text-upsert! conn (hash-ref form 'id) (hash-ref form 'version_id)
                     "Produced by the TMach document pipeline. Total: 1200 USD.")
  (check-equal? (sort (kg-list-unextracted conn alice) string<?)
                (sort (list (hash-ref src 'id) (hash-ref form 'id)) string<?)
                "before the derivation row exists, both are ordinary documents")

  ;; …and the test is the DERIVATION ROW, not the `.form.md` suffix: the extracted
  ;; JSON, the forms, the translations, the redactions and the proposals are all
  ;; somebody's output, and a suffix list would have to track seven tools.
  (repo-inherit! conn alice #:source (hash-ref src 'id) #:target (hash-ref form 'id)
                 #:step-id "form")
  (check-equal? (kg-list-unextracted conn alice) (list (hash-ref src 'id))
                "only the source is offered")
  ;; the exclusion is in the WINDOW, not applied after the LIMIT: a batch of
  ;; derived documents must not consume slots and leave a page empty with real
  ;; documents behind it
  (check-equal? (kg-list-unextracted conn alice #:limit 1) (list (hash-ref src 'id))
                "a window of one still reaches the source")
  (disconnect conn))

(test-case "a description the model answered as JSON null is no description, not a driver error"
  ;; found against a real model: `"description": null` reached the INSERT as the
  ;; jsexpr null and the write failed with "cannot convert given value to SQL type"
  (define conn (fresh))
  (define-values (uid tid) (bootstrap! conn #:username "alice"))
  (define alice (user-principal conn uid tid))
  (define o (repo-put! conn alice #:key "reports/null.txt"
                       #:port (open-input-bytes #"Acme Robotics builds drones.")
                       #:content-type "text/plain" #:filename "null.txt" #:visibility "team"))
  (kg-upsert! conn tid (hash-ref o 'id) (hash-ref o 'version_id)
              (hasheq 'entities (list (hasheq 'type "organization" 'name "Acme Robotics"
                                              'description 'null 'snippet "Acme Robotics builds"))
                      'relations '()))
  (check-equal? (query-value conn "SELECT description FROM kg_entities WHERE team_id = ?" tid) ""))

;; ---- RG-36: the rule is applied per item ----------------------------------------------------
;; Measured with a real model: one snippet that was not character-exact used to refuse the whole
;; reply, which was 361 of 388 replies. These pin what is kept, what is dropped, and what is stored.

(define WRAPPED "Acme Robotics hired Ada Lovelace as chief\nengineer in 2026.\nAcme Robotics is a customer of Globex Media.")

(define (scripted j) (lambda (p #:system [s #f]) (values (jsexpr->string j) 5)))

(test-case "RG-36: an item that fails is dropped, and the items that pass are kept"
  (define j (extraction
             #:entities (list (hasheq 'type "organization" 'name "Acme Robotics" 'description "" 'snippet "Acme Robotics hired Ada Lovelace")
                              (hasheq 'type "person" 'name "Ada Lovelace" 'description "" 'snippet "Ada Lovelace as chief engineer")
                              (hasheq 'type "organization" 'name "Initech" 'description "" 'snippet "Initech bought everything"))
             #:relations (list (hasheq 'subject "Ada Lovelace" 'predicate "works_at" 'object "Acme Robotics" 'snippet "hired Ada Lovelace as chief engineer")
                               ;; its object was dropped, so it goes with it
                               (hasheq 'subject "Acme Robotics" 'predicate "bought_by" 'object "Initech" 'snippet "Acme Robotics hired")
                               ;; both ends are kept and the snippet is invented
                               (hasheq 'subject "Acme Robotics" 'predicate "sued" 'object "Ada Lovelace" 'snippet "Acme sued Ada"))))
  (define-values (cleaned problems) (sift-extraction j TEXT))
  (check-equal? (map (lambda (e) (hash-ref e 'name)) (hash-ref cleaned 'entities)) '("Acme Robotics" "Ada Lovelace"))
  (check-equal? (map (lambda (r) (hash-ref r 'predicate)) (hash-ref cleaned 'relations)) '("works_at"))
  (check-equal? (length problems) 3 "one entity and two relations, each named")
  (check-true (and (ormap (lambda (m) (regexp-match? #rx"Initech.*not verbatim" m)) problems) #t))
  (check-true (and (ormap (lambda (m) (regexp-match? #rx"object \"Initech\" is not an entity" m)) problems) #t))
  ;; through the seam, the document is written and the count of what went is reported
  (define-values (x _t _w _tr) (extract-document TEXT #:chat (scripted j)))
  (check-equal? (length (hash-ref x 'entities)) 2)
  (check-equal? (hash-ref x 'dropped) 3)
  (check-equal? (hash-ref x 'windows_unreadable) 0))

(test-case "RG-36: a snippet across a line break is kept, and what is stored is the document's own text"
  (define j (extraction))   ; the snippets are written with single spaces; WRAPPED breaks one of them
  (check-false (string-contains? WRAPPED "Ada Lovelace as chief engineer") "the fixture really does differ")
  (define-values (cleaned problems) (sift-extraction j WRAPPED))
  (check-equal? problems '())
  (for ([it (in-list (append (hash-ref cleaned 'entities) (hash-ref cleaned 'relations)))])
    (check-true (string-contains? WRAPPED (hash-ref it 'snippet))
                "every stored snippet is a verbatim substring of the document"))
  (check-equal? (locate-snippet WRAPPED "Ada Lovelace as chief engineer") "Ada Lovelace as chief\nengineer")
  ;; whitespace is the only thing forgiven: a changed word is still not in the document
  (check-false (locate-snippet WRAPPED "Ada Lovelace as chief scientist"))
  ;; and a snippet is a literal, never a pattern
  (check-false (locate-snippet "abc" "a.c"))
  (check-equal? (locate-snippet "cost (USD) is  10" "cost (USD) is 10") "cost (USD) is  10"))

(test-case "RG-36: a description that is not a string is made one before the merge reads its length"
  (define j (extraction #:entities (list (hasheq 'type "organization" 'name "Acme Robotics" 'description 'null 'snippet "Acme Robotics hired"))
                        #:relations '()))
  (define-values (x _t _w _tr) (extract-document (string-append TEXT "\n" TEXT) #:chat (scripted j) #:window 110))
  (check-equal? (hash-ref (car (hash-ref x 'entities)) 'description) ""))

(test-case "RG-36: one unreadable window does not cost the document; nothing readable still refuses"
  (define good (jsexpr->string (extraction #:entities (list (hasheq 'type "organization" 'name "Acme Robotics" 'description "" 'snippet "Acme Robotics hired"))
                                           #:relations '())))
  (define two (string-append TEXT "\n" TEXT))
  (define n (box 0))
  (define (first-bad p #:system [s #f])
    (set-box! n (add1 (unbox n)))
    (values (if (= (unbox n) 1) "I could not read that" good) 2))
  (define-values (x tokens windows _tr) (extract-document two #:chat first-bad #:window 110))
  (check-equal? windows 2)
  (check-equal? tokens 4 "both calls are metered, the unreadable one included")
  (check-equal? (length (hash-ref x 'entities)) 1)
  (check-equal? (hash-ref x 'windows_unreadable) 1)
  (check-exn #rx"extraction refused: .*not a JSON object"
             (lambda () (extract-document two #:chat (lambda (p #:system [s #f]) (values "no" 1)) #:window 110)))
  ;; RG-37: entities were proposed in every window and none passed. The replies were readable,
  ;; so that is an answer: an empty extraction that says so, not a refusal
  (let-values ([(x _t w _tr)
                (extract-document two #:window 110
                                  #:chat (scripted (extraction #:entities (list (hasheq 'type "person" 'name "Nobody" 'description "" 'snippet "never said"))
                                                               #:relations '())))])
    (check-equal? (hash-ref x 'entities) '())
    (check-equal? (hash-ref x 'nothing_kept) #t)
    (check-equal? (hash-ref x 'dropped) w "one dropped entity per window"))
  ;; a reply that proposes nothing is an answer, not a failure
  (define-values (empty _t2 _w2 _tr2) (extract-document TEXT #:chat (scripted (hasheq 'entities '() 'relations '()))))
  (check-equal? (hash-ref empty 'entities) '()))

(test-case "RG-36: the default window follows the model's context and the text's script"
  (define en (make-string 30000 #\a))
  (define ja (make-string 30000 #\あ))
  (define en-4k (extract-window-chars en #:context 4096))
  (define ja-4k (extract-window-chars ja #:context 4096))
  (check-true (< 6000 en-4k 7681) (format "English at a 4,096-token window: ~a" en-4k))
  (check-true (< 1400 ja-4k 1921) (format "Japanese at a 4,096-token window: ~a" ja-4k))
  (check-equal? (* 4 ja-4k) (- en-4k (remainder en-4k 4)) "one token per character against four")
  ;; the cap is still the ceiling when the window is large
  (check-equal? (extract-window-chars en #:context 32768) EXTRACT-TEXT-CAP)
  (check-true (< (extract-window-chars ja #:context 16384) EXTRACT-TEXT-CAP) "Japanese reaches the cap later")
  ;; and a tiny context cannot produce a window of a few characters
  (check-equal? (extract-window-chars ja #:context 512) EXTRACT-WINDOW-MIN)
  ;; so the same count of characters costs more model calls in Japanese than in English
  (define calls (box 0))
  (define (count p #:system [s #f]) (set-box! calls (add1 (unbox calls))) (values "{\"entities\":[],\"relations\":[]}" 1))
  (define-values (_x _t w-en _tr) (extract-document (make-string 12000 #\a) #:chat count))
  (define-values (_x2 _t2 w-ja _tr2) (extract-document (make-string 12000 #\あ) #:chat count))
  (check-true (> w-ja w-en) (format "~a Japanese windows against ~a English" w-ja w-en)))

;; ---- RG-38: a relation's end that is named in the text is kept --------------------------------

(define KENDO "Chiba Shusaku founded Hokushin Itto-ryu in Edo. The All Japan Kendo Federation is a member of\nthe International Kendo Federation. A Kyotoite trained there.")

(test-case "RG-38: an end the reply did not list is rescued when the text names it, and the mention is the document's own"
  (define j (hasheq 'entities (list (hasheq 'type "person" 'name "Chiba Shusaku" 'description "" 'snippet "Chiba Shusaku founded"))
                    'relations (list (hasheq 'subject "Chiba Shusaku" 'predicate "founded" 'object "hokushin itto-ryu"
                                             'snippet "Chiba Shusaku founded Hokushin Itto-ryu")
                                     ;; neither end is listed; both are in the text, across a line break
                                     (hasheq 'subject "All Japan Kendo Federation" 'predicate "member_of"
                                             'object "International Kendo Federation"
                                             'snippet "The All Japan Kendo Federation is a member of the International Kendo Federation"))))
  (define-values (cleaned problems) (sift-extraction j KENDO))
  (check-equal? problems '())
  (check-equal? (map (lambda (r) (hash-ref r 'predicate)) (hash-ref cleaned 'relations)) '("founded" "member_of"))
  (check-equal? (hash-ref cleaned 'rescued) 3)
  (define rescued (filter (lambda (e) (hash-ref e 'rescued #f)) (hash-ref cleaned 'entities)))
  ;; the stored name is the DOCUMENT's spelling, not the model's lower-casing
  (check-equal? (map (lambda (e) (hash-ref e 'name)) rescued)
                '("Hokushin Itto-ryu" "All Japan Kendo Federation" "International Kendo Federation"))
  (for ([e (in-list rescued)])
    (check-true (string-contains? KENDO (hash-ref e 'snippet)) "a rescued mention is verbatim document text")
    (check-equal? (hash-ref e 'type) "concept" "a placeholder; the write gives it the graph's type"))
  ;; the relation's snippet names the entity, so it is the mention
  (check-equal? (hash-ref (car rescued) 'snippet) "Chiba Shusaku founded Hokushin Itto-ryu"))

(test-case "RG-38: a name not in the text, inside a longer word, or on a relation dropped for its snippet is not rescued"
  (define (rel s o sn) (hasheq 'subject s 'predicate "p" 'object o 'snippet sn))
  (define base (list (hasheq 'type "person" 'name "Chiba Shusaku" 'description "" 'snippet "Chiba Shusaku founded")))
  (define-values (c1 p1)
    (sift-extraction (hasheq 'entities base
                             'relations (list (rel "Chiba Shusaku" "Osaka" "Chiba Shusaku founded")      ; not in the text
                                              (rel "Chiba Shusaku" "Kyoto" "A Kyotoite trained there")   ; only inside a word
                                              (rel "Chiba Shusaku" "Saku" "Chiba Shusaku founded")       ; only at a word's end
                                              (rel "Chiba Shusaku" "Edo" "Chiba Shusaku fought in Edo")  ; snippet invented
                                              (rel "Edo" "X" "founded Hokushin Itto-ryu in Edo")))       ; Edo passes, X does not
                     KENDO))
  (check-equal? (hash-ref c1 'relations) '())
  (check-equal? (hash-ref c1 'rescued) 0)
  (check-equal? (map (lambda (e) (hash-ref e 'name)) (hash-ref c1 'entities)) '("Chiba Shusaku")
                "a relation dropped for one end leaves no rescued entity for the other")
  (check-true (and (ormap (lambda (m) (regexp-match? #rx"object \"Kyoto\" is not an entity" m)) p1) #t))
  (check-true (and (ormap (lambda (m) (regexp-match? #rx"object \"X\" is not an entity" m)) p1) #t))
  ;; a CJK name has no word boundary to ask for
  (define-values (c2 _p2)
    (sift-extraction (hasheq 'entities (list (hasheq 'type "organization" 'name "全日本剣道連盟" 'snippet "全日本剣道連盟は"))
                             'relations (list (rel "全日本剣道連盟" "国際剣道連盟" "全日本剣道連盟は国際剣道連盟に加盟")))
                     "全日本剣道連盟は国際剣道連盟に加盟している。"))
  (check-equal? (length (hash-ref c2 'relations)) 1))

(test-case "RG-38: across windows a rescued name yields to one the model listed"
  (define x (merge-extractions
             (list (hasheq 'entities (list (hasheq 'type "concept" 'name "Kyoto" 'snippet "a" 'rescued #t)) 'relations '() 'rescued 1)
                   (hasheq 'entities (list (hasheq 'type "place" 'name "kyoto" 'snippet "b")
                                           (hasheq 'type "concept" 'name "Edo" 'snippet "c" 'rescued #t))
                           'relations '() 'rescued 1))))
  (check-equal? (map (lambda (e) (hash-ref e 'type)) (hash-ref x 'entities)) '("place" "concept"))
  (check-equal? (hash-ref x 'rescued) 2))

(test-case "RG-38: a rescued entity takes the type the team's graph already gives that name"
  (define conn (fresh))
  (define-values (uid tid) (bootstrap! conn #:username "alice"))
  (define alice (user-principal conn uid tid))
  (define (up! key text)
    (repo-put! conn alice #:key key #:port (open-input-bytes (string->bytes/utf-8 text)) #:content-type "text/plain" #:filename key))
  (define a (up! "a.txt" "Kyoto is a city. Kyoto hosts the Butokuden."))
  (kg-upsert! conn tid (hash-ref a 'id) (hash-ref a 'version_id)
              (hasheq 'entities (list (hasheq 'type "place" 'name "Kyoto" 'snippet "Kyoto is a city")) 'relations '()))
  (define b (up! "b.txt" "The Taikai was held at Kyoto by the Dai Nippon Butokukai."))
  (kg-upsert! conn tid (hash-ref b 'id) (hash-ref b 'version_id)
              (hasheq 'entities (list (hasheq 'type "event" 'name "Taikai" 'snippet "The Taikai")
                                      (hasheq 'type "concept" 'name "Kyoto" 'snippet "held at Kyoto" 'rescued #t)
                                      (hasheq 'type "concept" 'name "Dai Nippon Butokukai" 'snippet "the Dai Nippon Butokukai" 'rescued #t))
                      'relations (list (hasheq 'subject "Taikai" 'predicate "held_at" 'object "Kyoto" 'snippet "held at Kyoto"))))
  (define (types name) (query-list conn "SELECT type FROM kg_entities WHERE team_id = ? AND name_norm = ? ORDER BY type" tid name))
  (check-equal? (types "kyoto") '("place") "one Kyoto, not a place and a concept")
  (check-equal? (types "dai nippon butokukai") '("concept") "a name the graph has never seen is a concept")
  (check-equal? (query-value conn "SELECT COUNT(*) FROM kg_relations WHERE team_id = ?" tid) 1))

;; ---- RG-39: the team's guidance --------------------------------------------------------------

(test-case "RG-39: guidance is stored, bounded, cleared by an empty text, and refused when it is not text"
  (define conn (fresh))
  (define-values (_uid tid) (bootstrap! conn #:username "alice"))
  (check-equal? (kg-guidance-get conn tid) "")
  (check-equal? (hash-ref (kg-guidance-set! conn tid "  Schools, techniques and grades.\nfounded_by.  ") 'text)
                "Schools, techniques and grades.\nfounded_by.")
  (check-equal? (kg-guidance-get conn tid) "Schools, techniques and grades.\nfounded_by.")
  (check-exn #rx"the limit is 2000" (lambda () (kg-guidance-set! conn tid (make-string 2001 #\a))))
  (check-exn #rx"control characters" (lambda () (kg-guidance-set! conn tid "a\u0000b")))
  (check-exn #rx"must be a string" (lambda () (kg-guidance-set! conn tid 7)))
  (check-equal? (kg-guidance-get conn tid) "Schools, techniques and grades.\nfounded_by." "a refusal changes nothing")
  (kg-guidance-set! conn tid "")
  (check-equal? (kg-guidance-get conn tid) "")
  (check-equal? (query-value conn "SELECT COUNT(*) FROM instance_settings WHERE key = ?" (string-append "kg-guidance:" tid)) 0))

(test-case "RG-39: the guidance reaches the model after the platform's rules, and makes the window smaller"
  (define seen (box #f))
  (define (chat p #:system [s #f]) (set-box! seen s) (values "{\"entities\":[],\"relations\":[]}" 1))
  (extract-document TEXT #:chat chat #:guidance "Kendo: schools and techniques.")
  (define sys (unbox seen))
  (check-true (string-prefix? sys (extract-system "")) "the platform's prompt comes first, whole")
  (check-true (string-suffix? sys "Kendo: schools and techniques."))
  (extract-document TEXT #:chat chat)
  (check-equal? (unbox seen) (extract-system "") "no guidance is the prompt as it was")
  (define en (make-string 30000 #\a))
  (check-true (< (extract-window-chars en #:context 4096 #:guidance (make-string 1000 #\g))
                 (extract-window-chars en #:context 4096))))
