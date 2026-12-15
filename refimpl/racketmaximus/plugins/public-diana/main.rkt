#lang racket/base

;; plugins/public-diana/main.rkt — Diana's voice page without a session.
;;
;; A SEPARATE PLUGIN, ON PURPOSE. Whether an instance has a public door at all
;; is a deployment decision, and the honest way to make it is whether this
;; plugin is loaded: an instance that never wants one does not load it, and
;; there is no switch inside `diana` that somebody could leave on.
;;
;; WHO THE QUESTION RUNS AS. A public route has no principal (G13) and the
;; platform has no system principal, so a stranger cannot be a caller. A team
;; PUBLISHES a corpus instead: a row naming the team, the person whose reading
;; it is (whoever published it, who must stay an active member), and the prefix.
;; The question then runs as that person, through the same `ask-corpus` the
;; signed-in page uses, with two narrowings a stranger needs and a colleague
;; does not:
;;
;;   - the PREFIX is the row's, never the caller's, so nothing outside the
;;     published folder can be quoted;
;;   - a PRIVATE document under the prefix is never quoted, even though the
;;     publisher may read it. Filing something in a published folder should
;;     not be the way a private note goes public.
;;
;; WHAT IT COSTS AND WHO PAYS. Every question is a transcription, an embedding,
;; a model call and speech, billed to the publishing team's own budgets — so an
;; operator sees public use as that team's spend, and a team's daily limits are
;; also the ceiling on what strangers can spend. In front of that, two
;; throttles: per caller address and per corpus, both refused BEFORE anything
;; costly runs.
;;
;;   PUT    /api/x/public-diana/corpora/:slug   publish or update (settings:manage)
;;   GET    /api/x/public-diana/corpora         the team's published corpora (settings:manage)
;;   DELETE /api/x/public-diana/corpora/:slug   unpublish (settings:manage)
;;   GET    /api/x/public-diana/c/:slug         public: the title, if it is published
;;   POST   /api/x/public-diana/ask             public: {corpus: slug, text | audio, speak_first?}
;;   POST   /api/x/public-diana/speak           public: {token, n}, a later piece of that answer
;;
;; HEARING AN ANSWER SOONER WITHOUT A FREE SPEECH ROUTE (VAG-38). The signed-in
;; page speaks the first sentence with the answer and fetches the rest from
;; /speak, sending the text back (VAG-37). The public door cannot take text: a
;; speech route that synthesises whatever a stranger sends would spend the
;; publishing team's budget on anything. So with `speak_first` the rest of the
;; answer stays HERE, under a random one-time token, and the page asks for piece
;; n of that token. What can be spoken is only what this door just answered, once
;; per piece, for the address that asked, for REST-TTL seconds, while the corpus
;; is still published. The store is in memory, like the throttles: a restart, or
;; a piece asked of another replica, loses the remaining pieces, and the words
;; are on the screen anyway.
;;
;; The page is landing/index.html, served at /beta/bundle/public-diana/?c=<slug>.

(require racket/string json db-kit/portable
         (only-in racket/random crypto-random-bytes)
         (only-in file/sha1 bytes->hex-string)
         (only-in net/base64 base64-encode)
         (only-in "../diana/main.rkt" ask-corpus corpus-prefix speak-pcm)
         (only-in "../../domain/authz/authz.rkt" user-principal principal-team-id principal-user-id audit!)
         (only-in "../../domain/beta/antispam.rkt" make-limiter limiter-allow?))

(provide routes migrations
         ;; exported for the test
         published publish unpublish slug-ok? throttle! IP-MAX CORPUS-MAX WINDOW MAX-TEXT MAX-AUDIO-B64
         stash-rest! take-piece! rest-pending REST-TTL REST-MAX)

(define migrations
  (list
   (list "corpora"
         (string-append "CREATE TABLE x_public_diana_corpora ("
                        "  slug TEXT PRIMARY KEY,"
                        "  team_id TEXT NOT NULL,"
                        "  user_id TEXT NOT NULL,"
                        "  prefix TEXT NOT NULL,"
                        "  title TEXT NOT NULL,"
                        "  active INTEGER NOT NULL DEFAULT 1,"
                        "  created_epoch BIGINT NOT NULL,"
                        "  updated_epoch BIGINT NOT NULL)")
         "CREATE INDEX x_public_diana_corpora_team ON x_public_diana_corpora (team_id)")))

;; ---- the bounds -------------------------------------------------------------------
;; Per address: a person asking aloud manages a question every ten or fifteen
;; seconds, so 20 in ten minutes is generous for one listener and small for a
;; script. Per corpus: the ceiling across everybody, so a crowd (or many
;; addresses) still cannot spend a team's day in an hour. Both are in memory and
;; per process, like the sign-in and redemption throttles: a restart clearing
;; them costs nothing, and the team's own quotas are the durable bound behind them.
(define WINDOW 600)
(define IP-MAX 20)
(define CORPUS-MAX 300)
(define MAX-TEXT 500)
;; 30 seconds of 16 kHz mono WAV is ~960 KB, ~1.3 MB in base64
(define MAX-AUDIO-B64 1400000)

(define ip-limiter (make-limiter))
(define corpus-limiter (make-limiter))

;; -> #t, or raises the refusal. Both limiters are asked every time, IP first, so
;; one address cannot spend the corpus's allowance it has already been refused.
(define (throttle! ip slug #:now [now (current-seconds)])
  (unless (limiter-allow? ip-limiter (or ip "?") now #:max IP-MAX #:window WINDOW)
    (raise-user-error 'public-diana "too many questions from this address; wait a few minutes"))
  (unless (limiter-allow? corpus-limiter slug now #:max CORPUS-MAX #:window WINDOW)
    (raise-user-error 'public-diana "this corpus is answering too many questions right now; try again shortly"))
  #t)

;; ---- the rest of an answer, kept for its own listener (VAG-38) ---------------------
;; token -> (vector slug ip voice pieces taken expires). `pieces` is a vector of
;; strings; `taken` a mutable set of the indices already spoken.
(define REST-TTL 600)
;; a ceiling on what one process holds; past it the oldest entries go first
(define REST-MAX 2000)
(define rest-store (make-hash))
(define rest-lock (make-semaphore 1))

(define (sweep-rest! now)
  (for ([(k v) (in-hash rest-store)] #:when (<= (vector-ref v 5) now)) (hash-remove! rest-store k))
  (when (>= (hash-count rest-store) REST-MAX)
    (define by-age (sort (hash->list rest-store) < #:key (lambda (kv) (vector-ref (cdr kv) 5))))
    (for ([kv (in-list by-age)] [_ (in-range (- (hash-count rest-store) (sub1 REST-MAX)))])
      (hash-remove! rest-store (car kv)))))

;; -> the token
(define (stash-rest! slug ip voice pieces #:now [now (current-seconds)])
  (define token (bytes->hex-string (crypto-random-bytes 16)))
  (call-with-semaphore rest-lock
    (lambda ()
      (sweep-rest! now)
      (hash-set! rest-store token (vector slug ip voice (list->vector pieces) (make-hash) (+ now REST-TTL)))))
  token)

;; -> (values slug text voice), and the piece cannot be spoken again. One refusal
;; for an unknown token, an expired one, another address's, a piece already
;; spoken and a number out of range: none of them should teach a caller anything.
(define (take-piece! token n ip #:now [now (current-seconds)])
  (define (refuse) (raise-user-error 'public-diana "that piece of the answer is not available"))
  (call-with-semaphore rest-lock
    (lambda ()
      (sweep-rest! now)
      (define e (and (string? token) (hash-ref rest-store token #f)))
      (unless (and e (equal? (vector-ref e 1) (or ip "?"))
                   (exact-nonnegative-integer? n) (< n (vector-length (vector-ref e 3)))
                   (not (hash-ref (vector-ref e 4) n #f)))
        (refuse))
      (hash-set! (vector-ref e 4) n #t)
      (when (= (hash-count (vector-ref e 4)) (vector-length (vector-ref e 3)))
        (hash-remove! rest-store token))
      (values (vector-ref e 0) (vector-ref (vector-ref e 3) n) (vector-ref e 2)))))

;; for the test: how many answers are waiting for their later pieces
(define (rest-pending) (call-with-semaphore rest-lock (lambda () (hash-count rest-store))))

;; A slug is part of a public URL and a limiter key: lower case, digits and
;; dashes, 2 to 40 characters, starting with a letter.
(define (slug-ok? s) (and (string? s) (regexp-match? #px"^[a-z][a-z0-9-]{1,39}$" s)))

(define (body-of args) (let ([b (hash-ref args 'body)]) (if (hash? b) b (hasheq))))
(define (param args k) (hash-ref (hash-ref args 'params (hasheq)) k #f))

(define (row->json r)
  (hasheq 'slug (vector-ref r 0) 'prefix (vector-ref r 1) 'title (vector-ref r 2)
          'active (not (zero? (vector-ref r 3))) 'publisher (vector-ref r 4)
          'url (format "/beta/bundle/public-diana/?c=~a" (vector-ref r 0))))

;; ---- the team's own plane ---------------------------------------------------------

(define (publish conn p args)
  (define slug (param args 'slug))
  (unless (slug-ok? slug)
    (raise-user-error 'public-diana "slug must be 2-40 characters of a-z, 0-9 and -, starting with a letter"))
  (define b (body-of args))
  (define prefix (corpus-prefix (hash-ref b 'prefix #f)))
  (define title (let ([t (hash-ref b 'title #f)])
                  (if (and (string? t) (> (string-length (string-trim t)) 0))
                      (let ([t (string-trim t)]) (substring t 0 (min 80 (string-length t))))
                      prefix)))
  (define active (if (boolean? (hash-ref b 'active #t)) (hash-ref b 'active #t) #t))
  (define team (principal-team-id p))
  (define owner (query-maybe-value conn "SELECT team_id FROM x_public_diana_corpora WHERE slug = ?" slug))
  (when (and owner (not (equal? owner team)))
    (raise-user-error 'public-diana "the slug ~a is taken" slug))
  (define now (current-seconds))
  (if owner
      (query-exec conn (string-append "UPDATE x_public_diana_corpora SET user_id = ?, prefix = ?, title = ?, "
                                      "active = ?, updated_epoch = ? WHERE slug = ?")
                  (principal-user-id p) prefix title (if active 1 0) now slug)
      (query-exec conn (string-append "INSERT INTO x_public_diana_corpora "
                                      "(slug, team_id, user_id, prefix, title, active, created_epoch, updated_epoch) "
                                      "VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
                  slug team (principal-user-id p) prefix title (if active 1 0) now now))
  ;; Making documents readable by strangers is exactly what an audit trail is
  ;; for. The entry names the team whose documents they are, or the team's own
  ;; trail cannot see it.
  (audit! conn #:action (if active "diana.corpus.published" "diana.corpus.paused")
          #:actor-type "user" #:actor-id (principal-user-id p) #:team-id team
          #:resource-type "diana_corpus" #:resource-id slug
          #:meta (jsexpr->string (hasheq 'prefix prefix)))
  (row->json (vector slug prefix title (if active 1 0) (principal-user-id p))))

(define (corpora conn p args)
  (define team (principal-team-id p))
  (hasheq 'corpora
          (for/list ([r (in-list (query-rows conn
                                   (string-append "SELECT slug, prefix, title, active, user_id "
                                                  "FROM x_public_diana_corpora WHERE team_id = ? ORDER BY slug")
                                   team))])
            ;; what a stranger would reach, and what is held back, so the
            ;; publisher can see what publishing a folder means before anybody asks
            (define counts
              (query-row conn
                (string-append "SELECT COUNT(*), SUM(CASE WHEN visibility = 'private' THEN 1 ELSE 0 END) "
                               "FROM repo_objects WHERE team_id = ? AND deleted_at IS NULL "
                               "AND substr(key, 1, ?) = ?")
                team (string-length (vector-ref r 1)) (vector-ref r 1)))
            (hash-set* (row->json r)
                       'documents (vector-ref counts 0)
                       'private_withheld (let ([v (vector-ref counts 1)]) (if (number? v) v 0))))))

(define (unpublish conn p args)
  (define slug (param args 'slug))
  (define team (principal-team-id p))
  (define owner (query-maybe-value conn "SELECT team_id FROM x_public_diana_corpora WHERE slug = ?" slug))
  (unless (and owner (equal? owner team))
    (raise-user-error 'public-diana "no published corpus ~a in this team" slug))
  (query-exec conn "DELETE FROM x_public_diana_corpora WHERE slug = ?" slug)
  (audit! conn #:action "diana.corpus.unpublished" #:actor-type "user" #:actor-id (principal-user-id p)
          #:team-id team #:resource-type "diana_corpus" #:resource-id slug)
  (hasheq 'deleted slug))

;; ---- the public door ------------------------------------------------------------------

;; -> (vector team user prefix title) for an ACTIVE corpus whose publisher is
;; still an active member, or #f. A publisher who has left takes the door with
;; them: their reading is what the answers are made of.
(define (published conn slug)
  (and (slug-ok? slug)
       (query-maybe-row conn
         (string-append "SELECT c.team_id, c.user_id, c.prefix, c.title FROM x_public_diana_corpora c "
                        "JOIN memberships m ON m.team_id = c.team_id AND m.user_id = c.user_id "
                        "WHERE c.slug = ? AND c.active = 1 AND m.status = 'active'")
         slug)))

;; One answer for "not published", "paused" and "the publisher left", so the
;; door says nothing about a team's unpublished folders.
(define (no-such slug) (raise-user-error 'public-diana "no published corpus called ~a" slug))

(define (info conn args)
  (define slug (param args 'slug))
  (define row (published conn slug))
  (unless row (no-such slug))
  (hasheq 'slug slug 'title (vector-ref row 3)))

(define (public-ask conn args)
  (define b (body-of args))
  (define slug (let ([c (hash-ref b 'corpus #f)]) (and (string? c) (string-downcase (string-trim c)))))
  (define text (hash-ref b 'text #f))
  (define audio (hash-ref b 'audio #f))
  ;; the cheap refusals first: the shape, then the throttles, then the lookup
  (unless (slug-ok? slug) (no-such (or slug "")))
  (when (and (string? text) (> (string-length text) MAX-TEXT))
    (raise-user-error 'public-diana "a question is at most ~a characters" MAX-TEXT))
  (when (and (string? audio) (> (string-length audio) MAX-AUDIO-B64))
    (raise-user-error 'public-diana "a recording is at most 30 seconds"))
  (throttle! (hash-ref args 'client_ip #f) slug)
  (define row (published conn slug))
  (unless row (no-such slug))
  (define p (user-principal conn (vector-ref row 1) (vector-ref row 0)))
  ;; Only what a stranger may send is passed on: the question, the short
  ;; history and nothing that chooses a voice, a corpus or a model.
  (define safe (for/hasheq ([k (in-list '(text audio rate messages speak speak_first))] #:when (hash-has-key? b k))
                 (values k (hash-ref b k))))
  (define (not-private? id)
    (not (equal? (query-maybe-value conn "SELECT visibility FROM repo_objects WHERE id = ?" id) "private")))
  (define reply (ask-corpus conn p safe #:prefix (vector-ref row 2) #:admit-object? not-private?))
  ;; The corpus is named by its slug on this door; the prefix is the team's
  ;; folder layout and nobody outside it needs to read that.
  (define named (hash-set (hash-remove reply 'corpus) 'corpus slug))
  ;; The rest of a `speak_first` answer stays here (VAG-38): the page gets a
  ;; token and a count, never text to send back.
  (define rest (hash-ref reply 'spoken_rest #f))
  (cond
    [(not (list? rest)) named]
    [else
     (define stripped (hash-remove (hash-remove named 'spoken_rest) 'voice))
     (if (null? rest)
         (hash-set stripped 'rest_count 0)
         (hash-set* stripped
                    'rest_token (stash-rest! slug (or (hash-ref args 'client_ip #f) "?")
                                             (let ([v (hash-ref reply 'voice #f)]) (and (string? v) v))
                                             rest)
                    'rest_count (length rest)))]))

;; One later piece of an answer this door has just given, spoken as the
;; publisher and billed to the team's speech budget like the first piece was.
(define (public-speak conn args)
  (define b (body-of args))
  (define-values (slug text voice)
    (take-piece! (hash-ref b 'token #f) (hash-ref b 'n #f) (hash-ref args 'client_ip #f)))
  ;; unpublishing, pausing or the publisher leaving stops the rest of an answer too
  (define row (published conn slug))
  (unless row (no-such slug))
  (define p (user-principal conn (vector-ref row 1) (vector-ref row 0)))
  (define-values (pcm rate ch bits _mdl vc)
    (with-handlers ([exn:fail:user? raise]
                    [exn:fail? (lambda (e)
                                 (eprintf "public-diana: a piece could not be spoken: ~a\n" (exn-message e))
                                 (raise-user-error 'public-diana "that piece of the answer could not be spoken"))])
      (speak-pcm conn p text voice)))
  (hasheq 'audio (bytes->string/latin-1 (base64-encode pcm #"")) 'format "pcm_s16le"
          'rate rate 'channels ch 'bits bits 'voice (if (string? vc) vc 'null)))

(define routes
  (list (list "PUT" "/corpora/:slug" "settings:manage" publish
              "Publish one corpus (a key prefix) of the team's documents to Diana's public voice page: {prefix, title?, active?}. Questions run as the publisher, never quote a private document, and spend the team's budgets.")
        (list "GET" "/corpora" "settings:manage" corpora
              "The team's published corpora, with how many documents each reaches and how many private ones are held back.")
        (list "DELETE" "/corpora/:slug" "settings:manage" unpublish
              "Unpublish a corpus; its public page stops answering at once.")
        (list "GET" "/c/:slug" #f info
              "Public: the title of a published corpus, or the same refusal whether it was never published, is paused, or its publisher has left."
              'public)
        (list "POST" "/ask" #f public-ask
              "Public: a spoken or typed question to one published corpus, {corpus: slug, text | audio, messages?, speak_first?}. Throttled per address and per corpus. With speak_first only the first sentence is spoken and the rest is kept for /speak."
              'public)
        (list "POST" "/speak" #f public-speak
              "Public: one later piece of an answer this address was just given with speak_first, {token, n}. Each piece is spoken once, within ten minutes, and never from text the caller sends."
              'public)))
