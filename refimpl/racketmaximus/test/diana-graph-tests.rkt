#lang racket/base

;; test/diana-graph-tests.rkt — a conversation that walks the knowledge graph
;; (plugins/diana/graph.rkt).
;;
;;   raco test test/diana-graph-tests.rkt
;;
;;   1. the focus order is pinned > named > kept > answer, and nothing is a focus
;;      unless it was handed in;
;;   2. the focus entity's relations become passages keyed by a REAL document, so a
;;      citation of a graph fact still names one, and only documents under the
;;      corpus prefix count;
;;   3. the facts are bounded (documents and lines);
;;   4. against a real graph: the candidates come from the retrieved documents, a
;;      focus the caller may not see is #f, and the neighbourhood is nodes and edges.

(require rackunit racket/string racket/file racket/list
         db-kit/migrate
         "../domain/db/migrations.rkt"
         "db-fixture.rkt"
         "../domain/authz/authz.rkt"
         "../domain/repo/blobs.rkt"
         "../domain/repo/repo.rkt"
         "../domain/kg/kg.rkt"
         "../plugins/diana/graph.rkt"
         (only-in "../plugins/diana/main.rkt" corpora)
         (only-in "../domain/repo/extract.rkt" repo-text-upsert!)
         (only-in "../domain/ai/chunk.rkt" chunk-text)
         (only-in "../domain/ai/chunkstore.rkt" chunks-replace!))

;; ---- the pure rules -------------------------------------------------------------

(define (e id name) (hasheq 'id id 'name name 'type "person"))

(test-case "the focus order: pinned, then named, then kept, then the answer's"
  (define-values (f1 r1) (choose-focus #:pinned (e "p" "P") #:named (e "n" "N") #:kept (e "k" "K") #:answer (e "a" "A")))
  (check-equal? (list (hash-ref f1 'id) r1) '("p" "pinned"))
  (define-values (f2 r2) (choose-focus #:named (e "n" "N") #:kept (e "k" "K") #:answer (e "a" "A")))
  (check-equal? (list (hash-ref f2 'id) r2) '("n" "named"))
  (define-values (f3 r3) (choose-focus #:kept (e "k" "K") #:answer (e "a" "A")))
  (check-equal? (list (hash-ref f3 'id) r3) '("k" "kept") "a follow-up naming nothing stays where it was")
  (define-values (f4 r4) (choose-focus #:answer (e "a" "A")))
  (check-equal? (list (hash-ref f4 'id) r4) '("a" "answer"))
  (define-values (f5 r5) (choose-focus))
  (check-false f5)
  (check-false r5))

(define (m key snippet) (hasheq 'key key 'object_id (string-append "obj-" key) 'snippet snippet))
(define (r s p o . ms) (hasheq 'subject s 'predicate p 'object o 'mentions ms))

(test-case "a fact becomes a passage keyed by the document that states it, under the corpus only"
  (define ps
    (graph-passages "Chiba Shusaku"
                    (list (r "Chiba Shusaku" "founded" "Hokushin Itto-ryu" (m "kendo-en/hokushin.md" "Chiba founded it"))
                          (r "Chiba Shusaku" "taught_at" "Genbukan"
                             (m "pickleball/odd.md" "not this corpus")
                             (m "kendo-en/genbukan.md" "taught at the Genbukan"))
                          (r "Chiba Shusaku" "born_in" "Miyagi" (m "other/x.md" "outside the corpus"))
                          (r "Hokushin Itto-ryu" "part_of" "koryu" (m "kendo-en/hokushin.md" "a koryu")))
                    #:prefix "kendo-en/"))
  (check-equal? (map (lambda (x) (hash-ref x 'key)) ps) '("kendo-en/hokushin.md" "kendo-en/genbukan.md")
                "one passage per document, in first-appearance order, none from outside the corpus")
  (define t (hash-ref (car ps) 'text))
  (check-true (string-contains? t "Chiba Shusaku founded Hokushin Itto-ryu: \"Chiba founded it\""))
  (check-true (string-contains? t "Hokushin Itto-ryu part of koryu") "a predicate is read as words")
  (check-false (string-contains? (hash-ref (cadr ps) 'text) "not this corpus")
               "a mention outside the corpus is passed over for one inside it")
  (check-false (for/or ([x ps]) (string-contains? (hash-ref x 'text) "Miyagi"))
               "a fact stated only outside the corpus is not offered")
  (check-true (hash-ref (car ps) 'graph))
  (check-equal? (hash-ref (car ps) 'object_id) "obj-kendo-en/hokushin.md"))

(test-case "the facts are bounded: a few documents, a dozen lines"
  (define many
    (for/list ([i 30])
      (r "X" "knows" (format "Y~a" i) (m (format "c/d~a.md" (quotient i 2)) (make-string 400 #\a)))))
  (define ps (graph-passages "X" many #:prefix "c/"))
  (check-equal? (length ps) GRAPH-FACT-DOCS)
  (check-true (<= (for/sum ([x ps]) (sub1 (length (string-split (hash-ref x 'text) "\n")))) GRAPH-FACTS-MAX))
  (check-true (for/and ([x ps]) (< (string-length (hash-ref x 'text)) 2000)) "a snippet is clipped"))

(test-case "no relations, no passages"
  (check-equal? (graph-passages "X" '() #:prefix "c/") '()))

(test-case "a name matches without its accents, as a transcript spells it"
  (define cands (list (hasheq 'id "s" 'name "Hokushin Ittō-ryū" 'type "organization")
                      (hasheq 'id "k" 'name "剣道" 'type "concept")))
  (check-equal? (map (lambda (x) (hash-ref x 'id)) (answer-entities "who founded hokushin itto-ryu?" cands)) '("s"))
  (check-equal? (map (lambda (x) (hash-ref x 'id)) (answer-entities "剣道とは何ですか" cands)) '("k")
                "kanji pass through the fold unchanged"))

(test-case "a Japanese focus gets Japanese facts, with the document's words and no English predicate"
  (define ps (graph-passages "高野佐三郎"
                             (list (r "高野佐三郎" "studied_under" "山岡鉄舟" (m "kendo-ja/t.md" "山岡鉄舟に師事した")))
                             #:prefix "kendo-ja/"))
  (define t (hash-ref (car ps) 'text))
  (check-true (string-contains? t "知識グラフより"))
  (check-true (string-contains? t "高野佐三郎・山岡鉄舟：「山岡鉄舟に師事した」"))
  (check-false (regexp-match? #rx"[a-z]" t) "no English word in a Japanese facts block"))

(test-case "of entities sharing a name, the best-connected one; a tie goes to the smaller id"
  (define (w id n) (hasheq 'id id 'name "Hokushin Ittō-ryū" 'relations (for/list ([i n]) i)))
  (check-equal? (hash-ref (best-connected (list (w "a" 0) (w "b" 2) (w "c" 1))) 'id) "b")
  (check-equal? (hash-ref (best-connected (list (w "z" 1) (w "y" 1))) 'id) "y")
  (check-false (best-connected '()))
  (check-equal? (map (lambda (x) (hash-ref x 'id))
                     (same-name (hasheq 'name "hokushin itto-ryu")
                                (list (hasheq 'id "1" 'name "Hokushin Ittō-ryū") (hasheq 'id "2" 'name "Itto-ryu"))))
                '("1")))

(test-case "two entities of one name are one link"
  (check-equal? (map (lambda (x) (hash-ref x 'id))
                     (answer-entities "大日本武徳会は財団法人です"
                                      (list (hasheq 'id "a" 'name "大日本武徳会" 'type "organization")
                                            (hasheq 'id "b" 'name "大日本武徳会" 'type "concept"))))
                '("a")))

(test-case "a graph answer is spoken without its bracketed aliases"
  (check-equal? (spoken-graph-text "Chiba Sana (千葉さな) is a member of Hokushin Ittō-ryū.")
                "Chiba Sana is a member of Hokushin Ittō-ryū."))

(test-case "spoken commands are recognised; a real question that mentions one is not"
  (for ([q '("go back" "Back." "previous" "戻って" "前に戻る")]) (check-equal? (graph-command q) '(back) q))
  (for ([q '("show two hops" "Widen" "zoom out" "2ホップ" "広げて" "２ホップで")]) (check-equal? (graph-command q) '(hops 2) q))
  (for ([q '("one hop" "narrow it" "狭めて")]) (check-equal? (graph-command q) '(hops 1) q))
  (for ([q '("What is Chiba Shusaku connected to?" "what's related to the Butokukai"
             "高野佐三郎とつながっているのは？" "大日本武徳会と関係がある人は？")])
    (check-equal? (graph-command q) '(connections) q))
  (check-false (graph-command "Who founded Hokushin Itto-ryu?"))
  (check-false (graph-command "When did the kendo federation come back after the war and why?")
               "a long question that says back is a question")
  (check-false (graph-command "高野佐三郎とは誰ですか？")))

(test-case "a long Latin name answers to its first two words, and an alias in brackets to either half"
  (define cands (list (hasheq 'id "s" 'name "Chiba Shusaku Narimasa" 'type "person")
                      (hasheq 'id "n" 'name "Chiba Sana (千葉さな)" 'type "person")))
  (check-equal? (map (lambda (x) (hash-ref x 'id)) (answer-entities "what is chiba shusaku connected to?" cands)) '("s"))
  (check-equal? (map (lambda (x) (hash-ref x 'id)) (answer-entities "千葉さなについて" cands)) '("n"))
  (check-equal? (map (lambda (x) (hash-ref x 'id)) (answer-entities "tell me about chiba sana" cands)) '("n"))
  (check-equal? (answer-entities "who is chiba?" cands) '() "one word is not a name"))

(test-case "the fold drops Latin accents and keeps kana voicing marks"
  (define cands (list (hasheq 'id "p" 'name "ブログ" 'type "concept") (hasheq 'id "f" 'name "フロク" 'type "concept")))
  (check-equal? (map (lambda (x) (hash-ref x 'id)) (answer-entities "ブログについて" cands)) '("p")
                "プ is not フ"))

(test-case "connections are read from the focus's own edges, bounded, in the conversation's language"
  (define g (hasheq 'focus "a"
                    'nodes (list (hasheq 'id "a" 'name "Hokushin Ittō-ryū") (hasheq 'id "b" 'name "Chiba Shusaku")
                                 (hasheq 'id "c" 'name "kendō") (hasheq 'id "d" 'name "Chiba Sana")
                                 (hasheq 'id "e" 'name "elsewhere"))
                    'edges (list (hasheq 'from "a" 'to "b" 'predicate "founded_by")
                                 (hasheq 'from "a" 'to "c" 'predicate "teaches")
                                 (hasheq 'from "d" 'to "a" 'predicate "member_of")
                                 (hasheq 'from "b" 'to "e" 'predicate "visited"))))
  (check-equal? (connections-text g #:japanese? #f)
                (string-append "Hokushin Ittō-ryū has three connections in the knowledge graph. "
                               "Hokushin Ittō-ryū was founded by Chiba Shusaku. Hokushin Ittō-ryū teaches kendō. "
                               "Chiba Sana is a member of Hokushin Ittō-ryū."))
  (check-equal? (connections-text g #:japanese? #f #:limit 2)
                (string-append "Hokushin Ittō-ryū has three connections in the knowledge graph. "
                               "Hokushin Ittō-ryū was founded by Chiba Shusaku. Hokushin Ittō-ryū teaches kendō. "
                               "And one more."))
  (check-equal? (connections-text (hasheq 'focus "m" 'nodes (list (hasheq 'id "m" 'name "mokuroku")
                                                                  (hasheq 'id "h" 'name "Hokushin Ittō-ryū"))
                                          'edges (list (hasheq 'from "h" 'to "m" 'predicate "uses")))
                                  #:japanese? #f)
                "mokuroku has one connection in the knowledge graph: Hokushin Ittō-ryū uses mokuroku."
                "the reported case, as a sentence")
  (check-equal? (connections-text g #:japanese? #t)
                "Hokushin Ittō-ryūは、Chiba Shusaku、kendō、Chiba Sanaとつながっています。")
  (check-equal? (connections-text (hash-set g 'edges '()) #:japanese? #f)
                "The knowledge graph has no connections for Hokushin Ittō-ryū yet."))

(test-case "hops is 1 unless it is exactly 2"
  (check-equal? (map graph-hops (list 1 2 3 0 "2" #f)) '(1 2 1 1 1 1)))

;; ---- against a real graph ---------------------------------------------------------

(define BLOB-ROOT (make-temporary-file "telemachus-dgraph-~a" 'directory))
(current-blob-root BLOB-ROOT)

(define (world)
  (define c (fresh-db #:migrate? #f))
  (migrate! c all-migrations)
  (define-values (uid tid) (bootstrap! c #:username "alice"))
  (define alice (user-principal c uid tid))
  (define bob-id (create-user! c #:username "bob" #:password "bob-pw-1"))
  (add-member! c #:user bob-id #:team tid #:role "member")
  (define bob (user-principal c bob-id tid))
  (define (up! p key text #:vis [vis "team"])
    (repo-put! c p #:key key #:port (open-input-bytes (string->bytes/utf-8 text))
               #:content-type "text/plain" #:filename key #:visibility vis))
  (values c tid alice bob up!))

(define (ent type name snippet) (hasheq 'type type 'name name 'description "" 'snippet snippet))
(define (rel s p o snippet) (hasheq 'subject s 'predicate p 'object o 'snippet snippet))

(test-case "the candidates are the retrieved documents' entities; the focus is visible or nothing"
  (define-values (c tid alice bob up!) (world))
  (define doc (up! alice "kendo-en/hokushin.md" "Chiba Shusaku founded Hokushin Itto-ryu."))
  (define secret (up! alice "kendo-en/secret.md" "Chiba Shusaku trained Sakamoto Ryoma." #:vis "private"))
  (kg-upsert! c tid (hash-ref doc 'id) (hash-ref doc 'version_id)
              (hasheq 'entities (list (ent "person" "Chiba Shusaku" "Chiba Shusaku")
                                      (ent "organization" "Hokushin Itto-ryu" "Hokushin Itto-ryu"))
                      'relations (list (rel "Chiba Shusaku" "founded" "Hokushin Itto-ryu" "Chiba Shusaku founded"))))
  (kg-upsert! c tid (hash-ref secret 'id) (hash-ref secret 'version_id)
              (hasheq 'entities (list (ent "person" "Chiba Shusaku" "Chiba Shusaku")
                                      (ent "person" "Sakamoto Ryoma" "Sakamoto Ryoma"))
                      'relations (list (rel "Chiba Shusaku" "trained" "Sakamoto Ryoma" "trained Sakamoto"))))

  (define cands (passage-candidates c bob (list (hasheq 'object_id (hash-ref doc 'id))
                                               (hasheq 'object_id (hash-ref doc 'id)))))
  (check-equal? (sort (map (lambda (x) (hash-ref x 'name)) cands) string<?)
                '("Chiba Shusaku" "Hokushin Itto-ryu") "once each, from the documents retrieved")
  (check-equal? (passage-candidates c bob (list (hasheq 'object_id (hash-ref secret 'id)))) '()
                "a document bob may not read offers him nothing")

  (define named (answer-entities "who founded hokushin itto-ryu?" cands))
  (check-equal? (hash-ref (car named) 'name) "Hokushin Itto-ryu" "the question names the school")

  (define chiba (for/first ([x cands] #:when (equal? (hash-ref x 'name) "Chiba Shusaku")) x))
  (define ryoma (car (kg-find c alice "Sakamoto")))
  (check-false (visible-focus c bob (hash-ref ryoma 'id)) "a focus only a private document names is #f for bob")
  (check-false (visible-focus c bob "no-such-entity") "…as one that does not exist")
  (check-false (visible-focus c bob 'null))

  (define seen (visible-focus c bob (hash-ref chiba 'id)))
  (check-equal? (map (lambda (x) (hash-ref x 'predicate)) (hash-ref seen 'relations)) '("founded")
                "bob's view of the focus carries only the relation he may read")
  (define facts (graph-passages (hash-ref seen 'name) (hash-ref seen 'relations) #:prefix "kendo-en/"))
  (check-equal? (map (lambda (x) (hash-ref x 'key)) facts) '("kendo-en/hokushin.md"))

  (define g-bob (focus-graph c bob (hash-ref chiba 'id) 1))
  (check-equal? (sort (map (lambda (n) (hash-ref n 'name)) (hash-ref g-bob 'nodes)) string<?)
                '("Chiba Shusaku" "Hokushin Itto-ryu") "the picture holds no one bob may not read about")
  (check-equal? (map (lambda (x) (hash-ref x 'predicate)) (hash-ref g-bob 'edges)) '("founded"))
  (check-equal? (hash-ref g-bob 'focus) (hash-ref chiba 'id))
  (check-equal? (sort (hash-keys g-bob) symbol<?) '(cap edges focus hops nodes truncated)
                "nodes and edges and nothing drawn: a page or an XR client lays it out")
  (check-equal? (length (hash-ref (focus-graph c alice (hash-ref chiba 'id) 1) 'nodes)) 3
                "alice, who may read both documents, sees the third node"))

(test-case "the folder list: searchable folders only, with counts; not Diana's recordings; not a folder you cannot read"
  (define-values (c tid alice bob up!) (world))
  (define (embedded! p key #:vis [vis "team"])
    (define text "Kendo is the way of the sword. Zanshin is the alertness that remains.")
    (define o (up! p key text #:vis vis))
    (define-values (cs _t) (chunk-text text))
    (repo-text-upsert! c (hash-ref o 'id) (hash-ref o 'version_id) text)
    (chunks-replace! c (hash-ref o 'id) (hash-ref o 'version_id) "test-embed" cs
                     (for/list ([i (in-range (length cs))]) (for/vector ([k 8]) (sin (+ i (* 0.37 k))))))
    o)
  (embedded! alice "kendo-en/a.md")
  (embedded! alice "kendo-en/b.md")
  (embedded! alice "kendo-ja/a.md")
  (embedded! alice "voice/diana/1.wav")
  (embedded! alice "secret/plan.md" #:vis "private")
  (up! alice "unindexed/only-text.md" "never embedded")
  (define (names p) (for/list ([x (hash-ref (corpora c p (hasheq)) 'corpora)])
                      (list (hash-ref x 'name) (hash-ref x 'documents))))
  (check-equal? (names bob) '(("kendo-en" 2) ("kendo-ja" 1))
                "no recordings, nothing unembedded, and no folder bob may not read")
  (check-equal? (names alice) '(("kendo-en" 2) ("kendo-ja" 1) ("secret" 1))
                "the owner of the private folder is offered it"))
