#lang racket/base

;; domain/research/ask.rkt — a question answered from the team's bookmarks, with
;; every citation naming the page and the archived version it was read from
;; (#191, RG-6 as measured by RG-35, with RG-10's citation rule).
;;
;; WHAT THIS IS, AND WHAT IT DELIBERATELY IS NOT. RG-6 designed a graph-first
;; retrieval and RG-35 measured it: worse than plain retrieval at every k in
;; both languages, and the vector-first expansion inside the noise. So the
;; retrieval here is plain `passages-for` and the knowledge graph is not in the
;; path. What #191 asked for that this does add is the PROVENANCE: a bookmark
;; exists because links rot (RG-2), and an answer quoting one says which archived
;; version said it, so the reader can open exactly the bytes that were quoted.
;;
;; THREE RULES, NONE OF THEM NEW:
;;   - the scan is `passages-for` under the `research/` prefix, so `can?` per
;;     document, the budget and the embedding model are the platform's;
;;   - a passage is admitted only when a BOOKMARK owns its object. The prefix
;;     narrows the scan; it does not make a document a bookmark, because a
;;     member may upload anything under `research/` by hand;
;;   - the citation rule is `citations.rkt`'s (HELP-15/16/22): a score floor
;;     before any model call, every citation resolved against what was offered,
;;     and an answer that cites every passage it was shown has cited nothing.
;;
;; The passages are fitted to the model's window by `prompt-fit.rkt`, the rule
;; Diana's spoken answer uses, because a Japanese page runs near one token per
;; character and an overflow drops the instructions first (#231).

(require racket/list racket/string
         db-kit/portable
         (only-in "../authz/authz.rkt" require-perm principal-team-id)
         (only-in "../ai/executor.rkt" run-chat model-configured? embed-configured? embed-model
                  model-context)
         (only-in "../ai/roles.rkt" model-role-executor)
         (only-in "../orgs/orgs.rkt" tenant-quota-record!)
         (only-in "../ai/citations.rkt" floor-admits? verify-citations cited-markers CITATION-REASONS)
         (only-in "../ai/prompt-fit.rkt" prompt-token-estimate fit-to-window)
         (only-in "../repo/passages.rkt" passages-for)
         (only-in "research.rkt" research-list))

(provide research-ask current-research-chat
         RESEARCH-PREFIX RESEARCH-SCORE-FLOOR RESEARCH-ASK-REASONS RESEARCH-ASK-PASSAGES
         RESEARCH-SYSTEM compose-research-prompt)

;; Where every bookmark's archive lives (RG-15: `research/<host>/<slug>-<id8>`).
(define RESEARCH-PREFIX "research/")

;; PROVISIONAL, as HELP-SCORE-FLOOR and Diana's ASK-SCORE-FLOOR are: it answers
;; "is anything bookmarked near this question at all", not "is this the right
;; passage", and it depends on the embedding model.
(define RESEARCH-SCORE-FLOOR 0.35)

;; Retrieved before admission, so a handful of hand-uploaded documents under
;; the prefix cannot crowd every bookmark out of the answer.
(define RESEARCH-ASK-PASSAGES 8)
(define RESEARCH-REPLY-TOKENS 500)
(define RESEARCH-WIRE-RESERVE 128)

;; A closed vocabulary (#123): the two the citation rule owns, then this
;; surface's own. `unconfigured` — no embedding model, so nothing can be
;; compared; `empty` — no bookmarked page has been embedded yet (Distil Bookmarks
;; or Embed Documents has not reached it); `nothing-relevant` — the floor;
;; `no-model` — the passages are returned and nothing composed an answer.
(define RESEARCH-ASK-REASONS
  (append CITATION-REASONS '("unconfigured" "empty" "nothing-relevant" "no-model")))

(define RESEARCH-SYSTEM
  (string-join
   (list
    "You answer questions using ONLY the numbered passages given to you. Each passage is from a web page the team bookmarked."
    ""
    "Rules:"
    "- Answer from the passages. Do not use anything you know from elsewhere."
    "- Write plain prose: a short answer, a few sentences or a short paragraph. No headings."
    "- After each statement, cite the passage it came from by its number in square brackets, like [2]."
    "- If the passages do not answer the question, say plainly that the bookmarks do not cover it,"
    "  and cite nothing. Do not guess."
    "- Answer in the same language as the question.")
   "\n"))

;; The model seam, as every model-backed path here has one, so a test needs no
;; model. `(prompt #:system #:executor) -> (values reply tokens)`.
(define (default-chat prompt #:system [sys #f] #:executor [ex #f])
  (run-chat prompt #:system sys #:temperature 0 #:executor ex))

(define current-research-chat (make-parameter default-chat))

;; A question with kana gets an explicit instruction to answer in Japanese:
;; qwen2.5:7b otherwise answers a Japanese question over Japanese passages in
;; Chinese on some runs (VAG-25). Kana is the test because kanji alone is also
;; Chinese.
(define (kana? s)
  (for/or ([ch (in-string s)]) (<= #x3040 (char->integer ch) #x30FF)))

(define (compose-research-prompt question passages)
  (string-join
   (append (list (format "Question: ~a" question) "" "Passages:")
           (for/list ([x (in-list passages)] [i (in-naturals 1)])
             (format "~a. [~a] ~a\n~a" i (hash-ref x 'key) (hash-ref x 'url)
                     (string-trim (hash-ref x 'text))))
           (if (kana? question) (list "" "日本語で答えてください。") '()))
   "\n"))

;; KG-7/LOC-5: bulk answering goes to the team's `utility` executor when one is
;; set, as help's does.
(define (utility-of conn p)
  (model-role-executor conn (principal-team-id p) "utility"))

;; When each quoted version was archived. `created_epoch` is stamped by
;; `repo-put!` (0045); a version older than that column reports null, never a
;; guess.
(define (version-epochs conn ids)
  (for/hash ([id (in-list (remove-duplicates ids))])
    (define v (query-maybe-value conn "SELECT created_epoch FROM repo_versions WHERE id = ?" id))
    (values id (if (and v (not (sql-null? v))) v 'null))))

(define (excerpt s)
  (define t (string-trim s))
  (if (> (string-length t) 240) (string-append (substring t 0 240) "…") t))

;; Answers a hash: 'answer (or null), 'citations, 'passages, 'reason (or null),
;; 'score, 'tokens, 'model. Never raises for one of the reasons above; raises
;; (as a caller's 400) only for an empty question.
(define (research-ask conn p question
                      #:floor [floor RESEARCH-SCORE-FLOOR]
                      #:limit [limit RESEARCH-ASK-PASSAGES]
                      #:context [ctx (model-context)])
  ;; Two questions, two permissions: whether the caller may use the bookmark
  ;; surface at all, and whether they may spend the team's AI allowance (the
  ;; question is embedded and then answered). `passages-for` checks the second
  ;; again, with `files:read`, on its own first line.
  (require-perm conn p "research:use")
  (require-perm conn p "chat:use")
  (define q (if (string? question) (string-trim question) ""))
  (when (string=? q "")
    (raise-user-error 'research-ask "a question is required"))
  (define (refusal reason #:passages [ps '()] #:score [top 'null])
    (hasheq 'answer 'null 'citations '() 'invented_citations '() 'passages ps 'reason reason
            'score top 'tokens 0 'model (or (embed-model) 'null)))
  (cond
    [(not (embed-configured?)) (refusal "unconfigured")]
    [else
     (define by-object
       (for/hash ([s (in-list (research-list conn (principal-team-id p)))]
                  #:when (string? (hash-ref s 'object_id)))
         (values (hash-ref s 'object_id) s)))
     (define rep (passages-for conn p q #:limit limit #:prefix RESEARCH-PREFIX))
     (define found
       (for/list ([x (in-list (hash-ref rep 'passages))]
                  #:when (hash-has-key? by-object (hash-ref x 'object_id)))
         (define s (hash-ref by-object (hash-ref x 'object_id)))
         (hash-set* x 'bookmark_id (hash-ref s 'id)
                    'url (hash-ref s 'url)
                    'title (hash-ref s 'title))))
     (define epochs (version-epochs conn (map (lambda (x) (hash-ref x 'version_id)) found)))
     (define ps (for/list ([x (in-list found)])
                  (hash-set x 'archived_epoch (hash-ref epochs (hash-ref x 'version_id)))))
     (define fixed (+ (prompt-token-estimate RESEARCH-SYSTEM)
                      RESEARCH-REPLY-TOKENS RESEARCH-WIRE-RESERVE))
     (define fitted (fit-to-window ps #:fixed fixed
                                   #:compose (lambda (try) (compose-research-prompt q try))
                                   #:context ctx))
     (define top (and (pair? fitted) (hash-ref (car fitted) 'score)))
     (define shown (map public-passage fitted))
     (cond
       [(null? fitted) (refusal "empty")]
       [(not (floor-admits? top floor)) (refusal "nothing-relevant" #:score top)]
       [(not (or (utility-of conn p) (model-configured?)))
        ;; The passages ARE the answer this instance can give (HELP-20's posture).
        (refusal "no-model" #:passages shown #:score top)]
       [else
        (define-values (reply tokens)
          ((current-research-chat) (compose-research-prompt q fitted)
                                   #:system RESEARCH-SYSTEM
                                   #:executor (utility-of conn p)))
        ;; One request and the completion's tokens, against the budget a chat
        ;; spends: this is a question somebody chose to ask, not a background
        ;; drain. The embedding was metered by `passages-for` itself.
        (tenant-quota-record! conn p "ai.requests" 1)
        (when (and (number? tokens) (> tokens 0))
          (tenant-quota-record! conn p "ai.tokens.total" tokens))
        (define offered (for/list ([x (in-list fitted)]) (hash-ref x 'key)))
        (define verdict (verify-citations reply offered))
        (hasheq 'answer reply
                'citations
                (for/list ([k (in-list (hash-ref verdict 'kept))])
                  ;; THE NUMBERS THE ANSWER USED, not the source's first passage.
                  ;; A page contributes several passages, so the `[6]` in the
                  ;; prose must be what the reader sees beside the page (HELP-23);
                  ;; the first live run listed `[1]` for an answer citing `[6]`.
                  ;; A citation by key rather than number falls back to the
                  ;; page's first passage. The excerpt is the cited passage's.
                  (define ns (or (cited-numbers reply offered k)
                                 (list (add1 (index-of offered k)))))
                  (hash-set* (public-passage (list-ref fitted (sub1 (car ns))))
                             'index (car ns)
                             'indices ns))
                'invented_citations (hash-ref verdict 'invented)
                'passages shown
                'reason (or (hash-ref verdict 'reason) 'null)
                'score top
                'tokens (if (number? tokens) tokens 0)
                'model (or (embed-model) 'null))])]))

;; The passage numbers in `reply` that resolve to key `k`, in the order the
;; answer uses them; #f when the answer named it only by key.
(define (cited-numbers reply offered k)
  (define ns
    (remove-duplicates
     (for*/list ([m (in-list (cited-markers reply))]
                 [n (in-value (string->number m))]
                 #:when (and (exact-integer? n) (<= 1 n (length offered))
                             (equal? (list-ref offered (sub1 n)) k)))
       n)))
  (and (pair? ns) ns))

;; What a reader is shown of a passage: where it came from, which archived
;; version, and the text. Nothing about the scan.
(define (public-passage x)
  (hasheq 'bookmark_id (hash-ref x 'bookmark_id)
          'url (hash-ref x 'url)
          'title (hash-ref x 'title)
          'key (hash-ref x 'key)
          'object_id (hash-ref x 'object_id)
          'version_id (hash-ref x 'version_id)
          'archived_epoch (hash-ref x 'archived_epoch)
          'score (hash-ref x 'score)
          'excerpt (excerpt (hash-ref x 'text))))
