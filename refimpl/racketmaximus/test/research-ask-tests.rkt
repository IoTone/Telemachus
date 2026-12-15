#lang racket/base

;; test/research-ask-tests.rkt — a question answered from the team's bookmarks
;; (#191, `domain/research/ask.rkt`).
;;   raco test test/research-ask-tests.rkt
;;   DATABASE_URL=postgres://… raco test test/research-ask-tests.rkt
;;
;; Both model seams are scripted: the embedder is a bag of words (so a question
;; that shares words with a page lands near it, as in retrieve-tests.rkt) and the
;; chat model is a function that records its prompt and answers a fixed reply.
;; None of this is a claim about recall; RG-35 is the measurement.
;;
;; A bookmark's archive is attached by hand (an embedded document under
;; `research/`, then the row pointed at it), which is the state a fetch followed
;; by Distil Bookmarks leaves behind. The fetch itself is research-tests.rkt's.

(require rackunit db-kit/portable racket/file racket/list racket/string
         db-kit/migrate
         "../domain/db/migrations.rkt"
         "db-fixture.rkt"
         "../domain/authz/authz.rkt"
         "../domain/repo/blobs.rkt"
         "../domain/repo/repo.rkt"
         "../domain/repo/extract.rkt"
         "../domain/repo/doc-tools.rkt"
         "../domain/ai/chunk.rkt"
         "../domain/ai/chunkstore.rkt"
         "../domain/ai/prompt-fit.rkt"
         "../domain/quota/quota.rkt"
         "../domain/research/research.rkt"
         "../domain/research/ask.rkt")

(define BLOB-ROOT (make-temporary-file "telemachus-rask-~a" 'directory))
(current-blob-root BLOB-ROOT)

(define (fresh)
  (define conn (fresh-db #:migrate? #f))
  (migrate! conn all-migrations)
  conn)

;; ENVN-2: the variable NAME is a value.
(define EMBED-URL-VAR "TMACH_EMBED_URL")
(define EMBED-MODEL-VAR "TMACH_EMBED_MODEL")
(define MODEL-URL-VAR "TMACH_MODEL_URL")

(define (with-env* pairs thunk)
  (define saved (for/list ([kv (in-list pairs)]) (cons (car kv) (getenv (car kv)))))
  (dynamic-wind
    (lambda () (for ([kv (in-list pairs)]) (putenv (car kv) (or (cdr kv) ""))))
    thunk
    (lambda () (for ([kv (in-list saved)]) (putenv (car kv) (or (cdr kv) ""))) (void))))

;; ---- the scripted embedder: a bag of words ------------------------------------
(define DIMS 64)
(define (bucket w)
  (modulo (for/fold ([h 7]) ([c (in-string (string-downcase w))])
            (modulo (+ (* h 31) (char->integer c)) 1000003))
          DIMS))
(define (bag text)
  (define v (make-vector DIMS 0.0))
  (for ([w (in-list (regexp-split #px"[^[:alnum:]]+" text))] #:when (> (string-length w) 0))
    (vector-set! v (bucket w) (+ 1.0 (vector-ref v (bucket w)))))
  v)
(define (script-embed texts)
  (values (for/list ([t (in-list texts)]) (bag t))
          (for/sum ([t (in-list texts)]) (string-length t))))

;; ---- the scripted chat model --------------------------------------------------
(define prompts (box '()))
(define (scripted reply)
  (lambda (prompt #:system [sys #f] #:executor [ex #f])
    (set-box! prompts (cons prompt (unbox prompts)))
    (values reply 42)))

;; `model?` — whether a chat model is configured at all.
(define (with-models thunk #:reply [reply "Octopuses have eight arms [1]."] #:model? [model? #t]
                     #:embed? [embed? #t])
  (set-box! prompts '())
  (with-env* (list (cons EMBED-URL-VAR (and embed? "http://127.0.0.1:1/v1/embeddings"))
                   (cons EMBED-MODEL-VAR "bag-of-words")
                   (cons MODEL-URL-VAR (and model? "http://127.0.0.1:1/v1/chat/completions")))
             (lambda ()
               (parameterize ([current-doc-embed script-embed]
                              [current-research-chat (scripted reply)])
                 (thunk)))))

;; ---- fixtures ------------------------------------------------------------------
(define (seed!)
  (define conn (fresh))
  (define-values (uid tid) (bootstrap! conn #:username "alice"))
  (values conn (user-principal conn uid tid) tid uid))

;; an embedded document, as the Embed Documents workflow leaves it
(define (embedded! conn p key text)
  (define o (repo-put! conn p #:key key #:port (open-input-bytes (string->bytes/utf-8 text))
                       #:content-type "text/html" #:filename key #:visibility "team"))
  (repo-text-upsert! conn (hash-ref o 'id) (hash-ref o 'version_id) text)
  (define-values (cs _t) (chunk-text text))
  (chunks-replace! conn (hash-ref o 'id) (hash-ref o 'version_id) "bag-of-words" cs
                   (for/list ([c (in-list cs)]) (bag (hash-ref c 'text))))
  o)

;; a bookmark whose archive is that document
(define (bookmarked! conn p tid uid url title text)
  (define key (string-append "research/example.com/" (string-downcase title) ".html"))
  (define o (embedded! conn p key text))
  (define id (research-create! conn #:team tid #:user uid #:url url #:title title #:note #f
                               #:created-by uid))
  (query-exec conn "UPDATE research_sources SET object_id = ?, object_key = ? WHERE id = ?"
              (hash-ref o 'id) key id)
  (values id o))

;; The bag of words scores far below a real embedder (help's notes: ~0.28 against
;; 0.55-0.80), so the cases pass their own floor rather than depend on today's
;; provisional value, which is the reason `#:floor` is an argument.
(define (ask conn p q) (research-ask conn p q #:floor 0.1))

(define OCTO "Octopuses are cephalopods with eight arms and remarkable problem solving.")
(define BRIDGE "Suspension bridges carry their deck on cables hung between tall towers.")

;; ---- 1. it answers, and every citation names the page and the version ----------
(test-case "an answer cites the bookmark, its URL and the archived version it quoted"
  (define-values (conn p tid uid) (seed!))
  (with-models
    (lambda ()
      (define-values (bid o) (bookmarked! conn p tid uid "https://example.com/octo" "Octo" OCTO))
      (bookmarked! conn p tid uid "https://example.com/bridge" "Bridge" BRIDGE)
      (define r (ask conn p "how many arms do octopuses have"))
      (check-equal? (hash-ref r 'reason) 'null)
      (check-equal? (hash-ref r 'answer) "Octopuses have eight arms [1].")
      (define cs (hash-ref r 'citations))
      (check-equal? (length cs) 1)
      (define c (car cs))
      (check-equal? (hash-ref c 'bookmark_id) bid)
      (check-equal? (hash-ref c 'url) "https://example.com/octo")
      (check-equal? (hash-ref c 'title) "Octo")
      (check-equal? (hash-ref c 'version_id) (hash-ref o 'version_id)
                    "the citation must name the archived version that was quoted")
      (check-true (exact-integer? (hash-ref c 'archived_epoch)))
      (check-equal? (hash-ref c 'index) 1)
      ;; the model was shown the URL beside the passage
      (check-true (string-contains? (car (unbox prompts)) "https://example.com/octo"))
      ;; one request and the completion's tokens, on the chat budget
      (check-equal? (quota-used conn "team" tid "ai.tokens.total" "total") 42)))
  (close-db! conn))

;; ---- 1b. the number in the prose is the number beside the source -----------------
(test-case "a citation reports the passage numbers the answer used, not the page's first"
  (define-values (conn p tid uid) (seed!))
  ;; a page long enough to be several passages, each about octopuses
  (define long-octo
    (string-join (for/list ([i 40]) (format "Octopus fact ~a: octopuses are cephalopods with eight arms." i)) " "))
  (with-models #:reply "Eight arms [3]."
    (lambda ()
      (bookmarked! conn p tid uid "https://example.com/octo" "Octo" long-octo)
      (define r (ask conn p "how many arms do octopuses have"))
      (check-true (>= (length (hash-ref r 'passages)) 3) "the fixture needs several passages from one page")
      (define c (car (hash-ref r 'citations)))
      (check-equal? (hash-ref c 'index) 3)
      (check-equal? (hash-ref c 'indices) '(3))))
  (close-db! conn))

;; ---- 2. the prefix narrows; it does not make a document a bookmark --------------
(test-case "a document under research/ that no bookmark owns is never offered"
  (define-values (conn p tid uid) (seed!))
  (with-models
    (lambda ()
      (embedded! conn p "research/example.com/stray.html" OCTO)
      (define r (ask conn p "how many arms do octopuses have"))
      (check-equal? (hash-ref r 'reason) "empty")
      (check-equal? (hash-ref r 'passages) '())
      (check-equal? (unbox prompts) '() "nothing should have been asked of the model")))
  (close-db! conn))

;; ---- 3. the floor ---------------------------------------------------------------
(test-case "a question nothing bookmarked is near is refused before any model call"
  (define-values (conn p tid uid) (seed!))
  (with-models
    (lambda ()
      (bookmarked! conn p tid uid "https://example.com/octo" "Octo" OCTO)
      (define r (ask conn p "zebra quartz violin"))
      (check-equal? (hash-ref r 'reason) "nothing-relevant")
      (check-equal? (hash-ref r 'answer) 'null)
      (check-equal? (unbox prompts) '())))
  (close-db! conn))

;; ---- 4. no chat model: the passages are the answer this instance can give -------
(test-case "with no chat model the passages come back with reason no-model"
  (define-values (conn p tid uid) (seed!))
  (with-models #:model? #f
    (lambda ()
      (bookmarked! conn p tid uid "https://example.com/octo" "Octo" OCTO)
      (define r (ask conn p "how many arms do octopuses have"))
      (check-equal? (hash-ref r 'reason) "no-model")
      (check-equal? (length (hash-ref r 'passages)) 1)
      (check-equal? (hash-ref (car (hash-ref r 'passages)) 'url) "https://example.com/octo")
      (check-equal? (unbox prompts) '())))
  (close-db! conn))

;; ---- 5. no embedder ---------------------------------------------------------------
(test-case "with no embedding model the answer is a reason, not an error"
  (define-values (conn p tid uid) (seed!))
  (with-models #:embed? #f
    (lambda ()
      (define r (ask conn p "anything"))
      (check-equal? (hash-ref r 'reason) "unconfigured")))
  (close-db! conn))

;; ---- 6. the citation rule is citations.rkt's ----------------------------------
(test-case "a citation to a passage that was not offered is dropped and reported"
  (define-values (conn p tid uid) (seed!))
  (with-models #:reply "Eight arms [7]."
    (lambda ()
      (bookmarked! conn p tid uid "https://example.com/octo" "Octo" OCTO)
      (define r (ask conn p "how many arms do octopuses have"))
      (check-equal? (hash-ref r 'citations) '())
      (check-equal? (hash-ref r 'invented_citations) '("7"))
      (check-equal? (hash-ref r 'reason) "uncited")))
  (close-db! conn))

;; ---- 7. two permissions ---------------------------------------------------------
(test-case "a viewer, who holds neither research:use nor chat:use, is refused"
  (define-values (conn p tid uid) (seed!))
  (define vic (create-user! conn #:username "vic" #:password "pw-fixture-1"))
  (add-member! conn #:team tid #:user vic #:role "viewer")
  (with-models
    (lambda ()
      (check-exn #rx"research:use"
                 (lambda () (research-ask conn (user-principal conn vic tid) "octopuses")))))
  (close-db! conn))

;; ---- 8. the question ------------------------------------------------------------
(test-case "an empty question is the caller's mistake"
  (define-values (conn p tid uid) (seed!))
  (with-models
    (lambda ()
      (check-exn exn:fail:user? (lambda () (ask conn p "   ")))))
  (close-db! conn))

;; ---- 9. the prompt --------------------------------------------------------------
(test-case "a question with kana asks for a Japanese answer; one without does not"
  (define ps (list (hasheq 'key "research/a.html" 'url "https://a.example/" 'text "本文")))
  (check-true (string-contains? (compose-research-prompt "これは何ですか" ps) "日本語で答えてください"))
  (check-false (string-contains? (compose-research-prompt "what is this" ps) "日本語")))

;; ---- 10. the window -------------------------------------------------------------
(test-case "fit-to-window keeps the best item always and stops where the estimate overflows"
  (define items (for/list ([i 5]) (make-string 400 #\剣)))
  (define kept (fit-to-window items #:fixed 3000 #:compose (lambda (xs) (apply string-append xs))
                              #:context 4096))
  ;; 3000 + 400·n <= 4096 holds for n = 2, not for 3
  (check-equal? (length kept) 2)
  (check-equal? (length (fit-to-window items #:fixed 5000 #:compose (lambda (xs) (apply string-append xs))
                                       #:context 4096))
                1 "the first item is kept even when nothing fits")
  (check-equal? (prompt-token-estimate "abcdefgh") 2))
