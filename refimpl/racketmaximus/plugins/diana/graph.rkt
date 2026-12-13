#lang racket/base

;; plugins/diana/graph.rkt — a conversation that walks the knowledge graph.
;;
;; Each signed-in answer carries a FOCUS entity and that entity's neighbourhood
;; as plain nodes and edges. The page draws it; a later client (a 3-D or XR one)
;; can draw the same data its own way, which is why nothing here is a picture.
;;
;; THE SERVER CHOOSES THE FOCUS, NOT THE MODEL. A 7B model on a 4,096-token
;; window is unreliable at tool calls, and a wrong lookup draws the wrong graph
;; with nothing to say so. The order is fixed (`choose-focus`):
;;   1. pinned   the page asked for this entity (a node was clicked)
;;   2. named    the question names an entity found on the retrieved documents
;;   3. kept     the previous turn's focus, so "what else is he connected to?" stays put
;;   4. answer   the first entity the answer names
;;
;; THE GRAPH ADDS TO THE DOCUMENTS, NEVER REPLACES THEM. RG-35 measured
;; graph-first retrieval as worse than plain retrieval, so the passages still
;; decide the answer. The focus entity's relations ride along as extra numbered
;; passages (`graph-passages`), one per source document and keyed by that
;; document, so a citation of a graph fact still names a real document and
;; `verify-citations` holds it to what was offered.
;;
;; THE CORPUS IS THE BOUNDARY. Entities are team-wide, but a candidate comes
;; only from the retrieved passages (which are prefix-scoped), and a relation is
;; offered only through a mention on a document under the corpus prefix. A
;; neighbour drawn in the picture may still be one the team's other documents
;; name; it is visible to the caller under KG-3 like any other node.

(require racket/list racket/string
         "../../domain/kg/kg.rkt")

(provide answer-entities ANSWER-ENTITIES-MAX same-name best-connected
         choose-focus graph-passages GRAPH-FACTS-MAX GRAPH-FACT-DOCS
         passage-candidates visible-focus focus-graph graph-hops)

;; THE ENTITIES A TEXT NAMES, from a list of candidates: kept when the name
;; appears in the text, ignoring case and accents. Accents matter because a
;; transcript never carries them: "Hokushin Itto-ryu" spoken is "Hokushin
;; Ittō-ryū" in the graph, and a match that needed the macron would never fire
;; for a voice question. Ordered by where the name first
;; appears (the longer name first at one place, so "Hokushin Itto-ryu" beats
;; "Itto-ryu"), one per id and one per name (two entities of one name but
;; different types, KG-4, would otherwise read as the same link twice), at most ANSWER-ENTITIES-MAX, and a one-character
;; name is never matched (a single kanji would match half of any Japanese text).
(define ANSWER-ENTITIES-MAX 8)

;; lower case, with Latin accents taken out (ō -> o): decompose, drop the
;; combining diacritics block (U+0300-036F) only, recompose. Kana voicing marks
;; are combining marks too (プ is フ plus U+309A), so dropping every combining
;; mark would turn プ into フ and げ into け; they are kept and recomposed. NFKD
;; also makes a full-width digit an ordinary one.
(define (fold s)
  (string-normalize-nfc
   (list->string
    (for/list ([ch (in-string (string-normalize-nfkd (string-downcase s)))]
               #:unless (<= #x0300 (char->integer ch) #x036F))
      ch))))

;; The candidates that share an entity's name (ignoring case and accents). The
;; graph does not merge across types (KG-4), so "Hokushin Ittō-ryū" may be both a
;; school and a concept, and only one of them carries the relations.
(define (same-name e candidates)
  (define n (fold (hash-ref e 'name "")))
  (for/list ([c (in-list candidates)] #:when (equal? (fold (hash-ref c 'name "")) n)) c))

;; Of whole entities (as `kg-entity` answers them), the one with the most
;; relations; ties go to the smaller id, so the choice is the same everywhere.
(define (best-connected es)
  (for/fold ([best #f]) ([e (in-list es)])
    (define (score x) (length (hash-ref x 'relations '())))
    (cond [(not best) e]
          [(> (score e) (score best)) e]
          [(and (= (score e) (score best)) (string<? (hash-ref e 'id) (hash-ref best 'id))) e]
          [else best])))

;; THE SPELLINGS A NAME IS MATCHED BY: the whole name; each half of
;; "Chiba Sana (千葉さな)"; and, for a Latin name of three or more words, its
;; first two ("Chiba Shusaku" for "Chiba Shusaku Narimasa"), because people say
;; the short form. Never a single word: "Chiba" alone names two people here.
(define (name-keys name)
  (define n (fold name))
  (define m (regexp-match #px"^(.*?)\\s*[(（]([^)）]*)[)）]\\s*$" n))
  (define parts (if m (list n (string-trim (cadr m)) (string-trim (caddr m))) (list n)))
  (define short
    (for*/list ([x (in-list parts)]
                [ws (in-value (string-split x))]
                #:when (and (>= (length ws) 3) (regexp-match? #px"^[a-z]" x)))
      (string-join (take ws 2) " ")))
  (remove-duplicates (filter (lambda (k) (>= (string-length k) 2)) (append parts short))))

(define (answer-entities text candidates)
  (define low (fold text))
  (define hits
    (for*/list ([c (in-list candidates)]
                [at (in-value
                     (for*/fold ([best #f]) ([k (in-list (name-keys (hash-ref c 'name "")))]
                                             [m (in-value (regexp-match-positions (regexp-quote k) low))]
                                             #:when m)
                       (if best (min best (caar m)) (caar m))))]
                #:when at)
      (cons at c)))
  (define seen (make-hash))
  (define ordered
    (for/list ([h (in-list (sort hits (lambda (a b) (or (< (car a) (car b))
                                                         (and (= (car a) (car b))
                                                              (> (string-length (hash-ref (cdr a) 'name))
                                                                 (string-length (hash-ref (cdr b) 'name))))))))]
               #:unless (or (hash-ref seen (hash-ref (cdr h) 'id) #f)
                            (hash-ref seen (fold (hash-ref (cdr h) 'name)) #f)))
      (hash-set! seen (hash-ref (cdr h) 'id) #t)
      (hash-set! seen (fold (hash-ref (cdr h) 'name)) #t)
      (hasheq 'id (hash-ref (cdr h) 'id) 'name (hash-ref (cdr h) 'name) 'type (hash-ref (cdr h) 'type))))
  (if (> (length ordered) ANSWER-ENTITIES-MAX) (take ordered ANSWER-ENTITIES-MAX) ordered))

;; -> (values entity-or-#f reason-or-#f). Each argument is an entity (a hash
;; with at least 'id and 'name) the caller may see, or #f. Pure: the impure
;; half has already asked whether each is visible.
(define (choose-focus #:pinned [pinned #f] #:named [named #f] #:kept [kept #f] #:answer [answer #f])
  (cond [pinned (values pinned "pinned")]
        [named  (values named "named")]
        [kept   (values kept "kept")]
        [answer (values answer "answer")]
        [else   (values #f #f)]))

;; THE FOCUS ENTITY'S RELATIONS AS PASSAGES the model may cite. `relations` is
;; `kg-entity`'s list: each with 'subject, 'predicate, 'object and 'mentions,
;; where a mention carries the source document's 'key, 'object_id and the
;; verbatim 'snippet. One passage per document, in the order the documents first
;; appear, at most GRAPH-FACT-DOCS passages and GRAPH-FACTS-MAX facts. Only a
;; mention on a document under `prefix` counts.
;;
;; THE FACTS ARE WRITTEN IN THE FOCUS'S LANGUAGE. A predicate is an English
;; snake_case verb whatever the document's language, and measured on kendo-ja
;; with qwen2.5:7b, an English facts block beside Japanese passages turned a
;; Japanese answer into a Chinese one (the same question without it answered
;; in Japanese). So for a name in kana or kanji the header is Japanese and a
;; fact is the two names and the document's own words, with no predicate.
(define GRAPH-FACTS-MAX 12)
(define GRAPH-FACT-DOCS 3)
(define SNIPPET-MAX 160)

;; an extractor may leave a predicate empty; the fact is still a connection
(define (predicate-words p)
  (define w (string-trim (string-replace p "_" " ")))
  (if (string=? w "") "is related to" w))

(define (cjk? s)
  (for/or ([ch (in-string s)])
    (define n (char->integer ch))
    (or (<= #x3040 n #x30FF) (<= #x3400 n #x9FFF))))

(define (clip s n)
  (define t (string-normalize-spaces s))
  (if (> (string-length t) n) (string-append (substring t 0 n) "…") t))

(define (graph-passages focus-name relations #:prefix prefix)
  (define ja? (cjk? focus-name))
  (define by-doc (make-hash))   ; key -> (cons object_id reversed-lines)
  (define docs '())             ; reversed first-appearance order
  (define n 0)
  (for ([r (in-list relations)] #:break (>= n GRAPH-FACTS-MAX))
    (define m (for/first ([m (in-list (hash-ref r 'mentions '()))]
                          #:when (string-prefix? (hash-ref m 'key "") prefix))
                m))
    (when m
      (define k (hash-ref m 'key))
      (define known? (hash-has-key? by-doc k))
      (when (or known? (< (length docs) GRAPH-FACT-DOCS))
        (unless known?
          (set! docs (cons k docs))
          (hash-set! by-doc k (cons (hash-ref m 'object_id) '())))
        (define line
          (if ja?
              (format "- ~a・~a：「~a」"
                      (hash-ref r 'subject) (hash-ref r 'object) (clip (hash-ref m 'snippet "") SNIPPET-MAX))
              (format "- ~a ~a ~a: \"~a\""
                      (hash-ref r 'subject) (predicate-words (hash-ref r 'predicate)) (hash-ref r 'object)
                      (clip (hash-ref m 'snippet "") SNIPPET-MAX))))
        (hash-update! by-doc k (lambda (v) (cons (car v) (cons line (cdr v)))))
        (set! n (add1 n)))))
  (for/list ([k (in-list (reverse docs))])
    (define v (hash-ref by-doc k))
    (hasheq 'key k
            'object_id (car v)
            'score 'null
            'graph #t
            'text (string-join
                   (cons (if ja?
                             (format "知識グラフより、この文書が「~a」について述べていること：" focus-name)
                             (format "Knowledge-graph facts about ~a, as this document states them:" focus-name))
                         (reverse (cdr v)))
                   "\n"))))

;; ---- the impure half ----------------------------------------------------------

;; The entities on the retrieved documents, once each: the candidates a question
;; may name. `kg-entities-on` asks `can?` on each document.
(define (passage-candidates conn p passages)
  (define seen (make-hash))
  (for*/list ([oid (in-list (remove-duplicates (for/list ([x (in-list passages)]) (hash-ref x 'object_id))))]
              [on (in-value (kg-entities-on conn p oid))]
              #:when on
              [e (in-list (hash-ref on 'entities))]
              #:unless (hash-ref seen (hash-ref e 'id) #f))
    (hash-set! seen (hash-ref e 'id) #t)
    e))

;; An entity id the page sent back, if it is still one the caller may see; the
;; whole entity (with its relations) or #f. A missing and an unreadable entity
;; are the same #f, as everywhere in the graph.
(define (visible-focus conn p id)
  (and (string? id) (> (string-length id) 0) (kg-entity conn p id)))

(define (graph-hops v) (if (and (exact-integer? v) (= v 2)) 2 1))

;; The neighbourhood to draw: `kg-graph`'s nodes and edges, nothing else.
(define (focus-graph conn p id hops)
  (define g (kg-graph conn p id #:hops (graph-hops hops)))
  (and g
       (hasheq 'focus (hash-ref g 'focus)
               'hops (hash-ref g 'hops)
               'cap (hash-ref g 'cap)
               'truncated (hash-ref g 'truncated)
               'nodes (hash-ref g 'nodes)
               'edges (hash-ref g 'edges))))

;; ---- spoken commands (slice 3) ---------------------------------------------------
;;
;; A few utterances move through the graph instead of asking the documents:
;;   back         "go back", "previous", 「戻って」
;;   hops 2 / 1   "two hops", "widen", "zoom out" / "one hop", "narrow", 「広げて」「狭めて」
;;   connections  "what is X connected to?", "what's related to X", 「Xとつながっているのは？」
;; They are answered from the graph alone, with no model call, which makes them
;; fast and exact about what the graph holds. Detection is by phrase, not by a
;; model, for VAG-31's reason. The navigation commands must be SHORT (a real
;; question that happens to contain "back" is not a command); asking for
;; connections may be phrased at any length.

(provide graph-command connections-text COMMAND-MAX-CHARS)

(define COMMAND-MAX-CHARS 40)

(define (graph-command question)
  (define q (fold (string-trim question)))
  (define short? (<= (string-length q) COMMAND-MAX-CHARS))
  (cond
    [(and short? (or (regexp-match? #px"^(please\\s+)?(go\\s+)?back\\b|^previous\\b|^undo\\b" q)
                     (regexp-match? #px"戻って|戻る|前に戻|もどって" q)))
     '(back)]
    [(and short? (or (regexp-match? #px"\\b(two|2)\\s+(hops?|steps?)\\b|\\bwiden\\b|\\bexpand\\b|\\bzoom\\s+out\\b" q)
                     (regexp-match? #px"2ホップ|２ホップ|広げて|拡大" q)))
     '(hops 2)]
    [(and short? (or (regexp-match? #px"\\b(one|1)\\s+(hop|step)\\b|\\bnarrow\\b|\\bzoom\\s+in\\b" q)
                     (regexp-match? #px"1ホップ|１ホップ|狭めて|縮小" q)))
     '(hops 1)]
    [(or (regexp-match? #px"\\bconnected\\s+(to|with)\\b|\\bconnections?\\b|\\brelated\\s+to\\b|\\blinked\\s+to\\b" q)
         (regexp-match? #px"つなが|繋が|関係(が|の)ある|関連(する|している|のある)" q))
     '(connections)]
    [else #f]))

;; What is spoken for "connections": the focus's own relations as whole
;; sentences, at most `limit`, then how many more. A relation is a sentence with
;; both names ("Hokushin Ittō-ryū uses mokuroku."), after one saying how many
;; there are, because a list of fragments ("mokuroku: Hokushin Ittō-ryū, uses.")
;; reads badly and is worse spoken. Japanese for a Japanese conversation, with
;; names only (the predicates are English, VAG-33).
;;
;; A predicate is an extractor's lower_snake_case verb, so it is made speakable
;; by rule, not by a model: "founded_by" -> "was founded by", "member_of" -> "is
;; a member of", "teaches" stays, an empty one is "is related to".
(define PREPOSITIONS '("by" "of" "in" "at" "to" "from" "with" "for" "on" "under" "as"))

(define (verbal pred)
  (define ws (string-split (string-replace pred "_" " ")))
  (cond
    [(null? ws) "is related to"]
    [else
     (define first (car ws))
     (define last-word (list-ref ws (sub1 (length ws))))
     (define prep? (and (pair? (cdr ws)) (member last-word PREPOSITIONS)))
     (cond
       [(and prep? (equal? last-word "by") (regexp-match? #px"ed$" first)) (string-append "was " (string-join ws " "))]
       [(and prep? (not (regexp-match? #px"(s|ed|ing)$" first))) (string-append "is a " (string-join ws " "))]
       [else (string-join ws " ")])]))

(define (count-words n)
  (case n [(1) "one"] [(2) "two"] [(3) "three"] [(4) "four"] [(5) "five"] [(6) "six"]
    [(7) "seven"] [(8) "eight"] [(9) "nine"] [(10) "ten"] [else (number->string n)]))

(define (connections-text g #:japanese? ja? #:limit [limit 6])
  (define by-id (for/hash ([n (in-list (hash-ref g 'nodes))]) (values (hash-ref n 'id) (hash-ref n 'name))))
  (define focus (hash-ref g 'focus))
  (define name (hash-ref by-id focus ""))
  (define mine (for/list ([e (in-list (hash-ref g 'edges))]
                          #:when (or (equal? (hash-ref e 'from) focus) (equal? (hash-ref e 'to) focus)))
                 e))
  (define shown (if (> (length mine) limit) (take mine limit) mine))
  (define more (- (length mine) (length shown)))
  (define (nm id) (hash-ref by-id id "?"))
  (cond
    [(null? mine)
     (if ja? (format "~aのつながりは、知識グラフにまだありません。" name)
             (format "The knowledge graph has no connections for ~a yet." name))]
    [ja?
     (define others (remove-duplicates
                     (for/list ([e (in-list shown)])
                       (nm (if (equal? (hash-ref e 'from) focus) (hash-ref e 'to) (hash-ref e 'from))))))
     (string-append (format "~aは、~aとつながっています。" name (string-join others "、"))
                    (if (> more 0) (format "ほかに~a件あります。" more) ""))]
    [else
     (define n (length mine))
     (define sentences
       (for/list ([e (in-list shown)])
         (format "~a ~a ~a." (nm (hash-ref e 'from)) (verbal (hash-ref e 'predicate)) (nm (hash-ref e 'to)))))
     (string-join
      (append (list (format "~a has ~a connection~a in the knowledge graph~a"
                            name (count-words n) (if (= n 1) "" "s") (if (= n 1) ":" ".")))
              sentences
              (if (> more 0) (list (format "And ~a more." (count-words more))) '()))
      " ")]))

;; What is SPOKEN of a graph answer: an alias in brackets is dropped, because an
;; English voice reading "(千葉さな)" spells it out or skips it unevenly.
(provide spoken-graph-text)
(define (spoken-graph-text s)
  (string-normalize-spaces (regexp-replace* #px"\\s*[(（][^)）]*[)）]" s "")))
