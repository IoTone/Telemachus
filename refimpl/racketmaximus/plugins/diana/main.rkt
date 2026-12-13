#lang racket/base

;; plugins/diana/main.rkt — the routes DianaCardputer, a pocket voice assistant on
;; an ESP32, uses in place of a hosted model.
;;
;; THE DEVICE RUNS THE CONVERSATION. It keeps the persona, the history and the
;; memory, and most of its tools act on the device itself (an IR remote, the AC,
;; music, timers, WiFi), so this platform cannot run them. A turn therefore
;; carries the device's tool list IN, and any tool calls the model makes go back
;; OUT for the device to run; the results come in on the next turn as ordinary
;; `tool` messages. That is OpenAI's own function-calling contract, and the reason
;; this is a plugin over the existing seams rather than a use of `/api/agent`,
;; whose tools are the platform's.
;;
;;   POST /api/x/diana/turn         a recording or text, plus history and tools
;;   POST /api/x/diana/speak        text -> PCM, base64
;;   POST /api/x/diana/transcribe   a recording -> text, with no model call
;;   POST /api/x/diana/warm         load the model and have it read the device's prompt
;;   POST /api/x/diana/ask          a spoken or typed question, answered from ONE corpus
;;                                  of the team's documents (a key prefix), cited and spoken
;;
;; `ask` is the other direction from `turn`: the platform runs the conversation,
;; and the knowledge is the caller's own documents. Its page is `bundle/`, opened
;; from the console like any plugin page; `ask-corpus` is exported for the
;; public-diana plugin, which publishes one corpus without a session.
;;
;; Audio travels as base64 inside JSON, both ways. The device already streams
;; base64 to and from its hosted model this way without holding it in memory, and
;; a plugin route's body is JSON.
;;
;; A RECORDING IS KEPT BY DEFAULT, as a private voice note under `voice/diana/`
;; with its transcript as its text: a transcript says WHAT was heard, and only the
;; audio says why it was heard wrong. `keep_audio: false` transcribes without
;; storing anything. Everything else — metering, the request log, the egress
;; policy, `can?` on the stored recording — is the platform's own, reached
;; through the seams below and not re-implemented here.

(require racket/string racket/list racket/port json net/base64
         (only-in "../../domain/ai/executor.rkt"
                  model-exchange response-tokens estimate-tokens model-context
                  speak-exchange transcribe-exchange)
         (only-in "../../domain/ai/content.rkt" content->text)
         (only-in "../../domain/repo/repo.rkt" repo-put! repo-prefixes LIKE-ESCAPED prefix-pattern)
         (only-in db-kit/portable query-value)
         (only-in "../../domain/authz/authz.rkt" principal-team-id)
         (only-in "../../domain/repo/extract.rkt" repo-text-for)
         (only-in "../../domain/repo/voice-tools.rkt"
                  transcribe-object! meter-transcribe! meter-speak!)
         (only-in "../../domain/orgs/orgs.rkt" tenant-quota-check tenant-quota-record!)
         (only-in "../../domain/tools/faults.rkt" exn:fail:misconfigured?)
         (only-in "../../domain/repo/passages.rkt" passages-for)
         (only-in "../../domain/ai/citations.rkt" verify-citations floor-admits?)
         (only-in "../../domain/kg/kg-tools.rkt" cjk-char?)
         (only-in "../../domain/kg/kg.rkt" kg-entities-on)
         "graph.rkt" "speech.rkt"
         (only-in "../../config.rkt" tmach-env))

(provide routes
         ;; for the public-diana plugin, which answers the same question without a session
         ask-corpus corpus-prefix
         ;; exported for the test: the pure halves
         pcm->wav wav->pcm normalize-tools gemini->messages drop-heard-line tidy-reply mime-rate plain-words
         compose-ask spoken-text ASK-SCORE-FLOOR fit-passages prompt-token-estimate answer-voice
         answer-entities
         ;; exported for the test: the folder list, against a real database
         corpora)

;; ---- audio ---------------------------------------------------------------------

;; A 44-byte RIFF header around 16-bit mono PCM. The device records raw samples;
;; the transcription endpoint and the repository both want a file that says its
;; own rate.
(define (pcm->wav pcm rate)
  (define (u32 n) (integer->integer-bytes n 4 #f #f))
  (define (u16 n) (integer->integer-bytes n 2 #f #f))
  (bytes-append #"RIFF" (u32 (+ 36 (bytes-length pcm))) #"WAVE"
                #"fmt " (u32 16) (u16 1) (u16 1) (u32 rate) (u32 (* rate 2)) (u16 2) (u16 16)
                #"data" (u32 (bytes-length pcm)) pcm))

;; -> (values pcm rate channels bits). Walks the chunks rather than assuming the
;; data starts at byte 44: a writer may put a LIST chunk first. A data size that
;; runs past the end (a streaming writer's placeholder) means "the rest".
(define (wav->pcm wav)
  (define (u32 at) (integer-bytes->integer wav #f #f at (+ at 4)))
  (define (u16 at) (integer-bytes->integer wav #f #f at (+ at 2)))
  (define n (bytes-length wav))
  (unless (and (>= n 12) (equal? (subbytes wav 0 4) #"RIFF") (equal? (subbytes wav 8 12) #"WAVE"))
    (raise-user-error 'diana "the speech endpoint did not answer with a WAV file"))
  (let loop ([at 12] [rate #f] [ch #f] [bits #f])
    (when (> (+ at 8) n) (raise-user-error 'diana "the WAV file has no data chunk"))
    (define id (subbytes wav at (+ at 4)))
    (define size (u32 (+ at 4)))
    (define start (+ at 8))
    (cond
      [(equal? id #"fmt ") (loop (+ start size (modulo size 2)) (u32 (+ start 4)) (u16 (+ start 2)) (u16 (+ start 14)))]
      [(equal? id #"data")
       (unless rate (raise-user-error 'diana "the WAV file's data comes before its format"))
       (values (subbytes wav start (min n (+ start size))) rate ch bits)]
      [else (loop (+ start size (modulo size 2)) rate ch bits)])))

;; ---- tools -----------------------------------------------------------------------

;; Gemini's `[{functionDeclarations: [...]}]` with OBJECT/STRING types, or
;; OpenAI's `[{type: "function", function: {...}}]`, or a bare declaration. All
;; become OpenAI's, which is what the model server takes. Accepting the device's
;; existing declarations verbatim is what lets it switch backends without
;; rewriting twenty-four tool schemas.
(define (lower-types v)
  (cond
    [(hash? v) (for/hasheq ([(k x) (in-hash v)])
                 (values k (if (and (eq? k 'type) (string? x)) (string-downcase x) (lower-types x))))]
    [(list? v) (map lower-types v)]
    [else v]))

(define (normalize-tools t)
  (define (as-function d) (hasheq 'type "function" 'function (lower-types d)))
  (cond
    [(not (list? t)) '()]
    [else
     (append*
      (for/list ([e (in-list t)] #:when (hash? e))
        (cond
          [(list? (hash-ref e 'functionDeclarations #f))
           (map as-function (filter hash? (hash-ref e 'functionDeclarations)))]
          [(equal? (hash-ref e 'type #f) "function") (list (lower-types e))]
          [(string? (hash-ref e 'name #f)) (list (as-function e))]
          [else '()])))]))

;; ---- helpers -------------------------------------------------------------------------

(define (body-of args) (let ([b (hash-ref args 'body)]) (if (hash? b) b (hasheq))))
(define (str b k) (let ([v (hash-ref b k #f)]) (and (string? v) (> (string-length (string-trim v)) 0) v)))
(define (flag b k default) (let ([v (hash-ref b k default)]) (if (boolean? v) v default)))

(define (admit! conn p dim amount)
  (define d (tenant-quota-check conn p dim amount))
  (unless (hash-ref d 'allowed #t)
    (raise-user-error 'diana "over budget: ~a (used ~a of ~a)" dim
                      (hash-ref d 'used "?") (hash-ref d 'limit "?"))))

;; A seam that is not configured raises `exn:fail:misconfigured`, which a plugin
;; route would answer as a 500. It is the operator's to fix and the device should
;; say so, so it becomes the caller's 400 with the seam's own message.
(define (as-refusal thunk)
  (with-handlers ([exn:fail:misconfigured? (lambda (e) (raise-user-error 'diana "~a" (exn-message e)))])
    (thunk)))

(define (decode-audio b)
  (define s (str b 'audio))
  (and s
       (let ([raw (with-handlers ([exn:fail? (lambda (_) #f)])
                    (base64-decode (string->bytes/latin-1 s)))])
         (unless (and raw (> (bytes-length raw) 0))
           (raise-user-error 'diana "audio is not base64"))
         (if (and (>= (bytes-length raw) 12) (equal? (subbytes raw 0 4) #"RIFF"))
             raw
             (let ([rate (hash-ref b 'rate 16000)])
               (unless (exact-positive-integer? rate) (raise-user-error 'diana "rate must be a positive integer"))
               (pcm->wav raw rate))))))

;; -> (values transcript object-id-or-#f)
(define (hear! conn p b wav)
  (define language (str b 'language))
  (cond
    [(flag b 'keep_audio #t)
     (define o (repo-put! conn p #:key (format "~a~a.wav" RECORDINGS (current-milliseconds))
                          #:port (open-input-bytes wav) #:content-type "audio/wav"
                          #:filename "diana.wav" #:visibility "private"))
     (define id (hash-ref o 'id))
     (as-refusal (lambda ()
                   (transcribe-object! conn p (if language (hasheq 'object id 'language language)
                                                  (hasheq 'object id)))))
     (values (or (repo-text-for conn id) "") id)]
    [else
     (define-values (text _d _l _u _m)
       (as-refusal (lambda ()
                     (transcribe-exchange wav #:filename "diana.wav" #:content-type "audio/wav"
                                          #:language language #:who 'diana))))
     (meter-transcribe! conn p)
     (values text #f)]))

(define (transcript-of conn p b)
  (define wav (decode-audio b))
  (cond
    [wav (admit! conn p "ai.requests" 1)
         (admit! conn p "ai.transcriptions.total" 1)
         (hear! conn p b wav)]
    [else (values #f #f)]))

;; ---- the two calls every route makes ---------------------------------------------

;; One model call with the device's tools passed through.
;; -> (values text calls tokens model), `calls` as (hasheq 'id 'name 'arguments)
;; with `arguments` a JSON string.
(define (answer! conn p wire tools temp #:max-tokens [max-tokens #f])
  (unless (ormap (lambda (m) (not (equal? (hash-ref m 'role) "system"))) wire)
    (raise-user-error 'diana "nothing to answer: send audio, text or messages"))
  (admit! conn p "ai.requests" 1)
  (admit! conn p "ai.tokens.total" (estimate-tokens (jsexpr->string wire)))
  (define extras
    (for/fold ([h (hasheq)]) ([kv (in-list (list (cons 'tools (and (pair? tools) tools))
                                                 (cons 'max_tokens max-tokens)))]
                              #:when (cdr kv))
      (hash-set h (car kv) (cdr kv))))
  (define-values (resp _url mdl)
    (as-refusal (lambda ()
                  (model-exchange wire #:extras extras #:temperature temp #:who 'diana
                                  #:needs (if (null? tools) '() '(tools))))))
  (define msg (let ([c (hash-ref resp 'choices '())])
                (if (and (pair? c) (hash? (car c))) (hash-ref (car c) 'message (hasheq)) (hasheq))))
  ;; content->text answers (values text problem): a reply whose parts carry no
  ;; text is refused rather than turned into an empty answer
  (define-values (text problem) (content->text (hash-ref msg 'content 'null)))
  (when problem (raise-user-error 'diana "the model's reply could not be read: ~a" problem))
  (define calls
    (for/list ([tc (in-list (let ([v (hash-ref msg 'tool_calls '())]) (if (list? v) v '())))]
               [n (in-naturals)]
               #:when (hash? tc))
      (define f (hash-ref tc 'function (hasheq)))
      (define a (hash-ref f 'arguments "{}"))
      (hasheq 'id (let ([id (hash-ref tc 'id #f)]) (if (and (string? id) (> (string-length id) 0)) id (format "call_~a" n)))
              'name (hash-ref f 'name "")
              ;; OpenAI sends a JSON STRING; some servers send the object. Both
              ;; become the string here.
              'arguments (if (string? a) a (jsexpr->string a)))))
  (define tokens (or (response-tokens resp) (estimate-tokens (jsexpr->string wire) text)))
  (tenant-quota-record! conn p "ai.requests" 1)
  (tenant-quota-record! conn p "ai.tokens.total" tokens)
  (values text calls tokens mdl))

;; -> (values pcm rate channels bits model voice)
(define (speak-pcm conn p text voice)
  (define chars (string-length text))
  (admit! conn p "ai.requests" 1)
  (admit! conn p "ai.speech.total" chars)
  (define-values (wav _url mdl vc) (speak-exchange text #:voice voice #:who 'diana))
  (meter-speak! conn p chars)
  (define-values (pcm rate ch bits) (wav->pcm wav))
  (values pcm rate ch bits mdl vc))

(define (hasheq-maybe k v) (if v (list (cons k v)) '()))
(define (alist->hasheq l) (for/hasheq ([kv (in-list l)]) (values (car kv) (cdr kv))))
(define (b64 bs) (bytes->string/latin-1 (base64-encode bs #"")))

;; ---- the plain routes -------------------------------------------------------------

(define (turn conn p args)
  (define b (body-of args))
  (define history (filter (lambda (m) (and (hash? m) (string? (hash-ref m 'role #f))))
                          (let ([v (hash-ref b 'messages '())]) (if (list? v) v '()))))
  (define tools (normalize-tools (hash-ref b 'tools '())))
  (define-values (heard object-id) (transcript-of conn p b))
  (define said (or heard (str b 'text)))
  (define base (append (hasheq-maybe 'transcript heard) (hasheq-maybe 'object_id object-id)))
  (cond
    ;; Silence transcribes to "", and answering it would be the model talking to
    ;; nobody. The device says it heard nothing.
    [(and heard (string=? (string-trim heard) ""))
     (alist->hasheq (append base (list (cons 'text "") (cons 'calls '()) (cons 'heard_nothing #t))))]
    [else
     (define wire (append (let ([s (str b 'system)]) (if s (list (hasheq 'role "system" 'content s)) '()))
                          history
                          (if said (list (hasheq 'role "user" 'content said)) '())))
     (define temp (let ([t (hash-ref b 'temperature 0.7)]) (if (real? t) t 0.7)))
     (define-values (text calls tokens mdl) (answer! conn p wire tools temp))
     (alist->hasheq
      (append base
              (list (cons 'text text)
                    (cons 'calls calls)
                    ;; the turn to append to the device's history as it stands.
                    ;; `tool_calls` only when there are some: OpenAI's own API
                    ;; refuses an empty array there.
                    (cons 'message (let ([m (hasheq 'role "assistant" 'content text)])
                                     (if (null? calls)
                                         m
                                         (hash-set m 'tool_calls
                                                   (for/list ([c (in-list calls)])
                                                     (hasheq 'id (hash-ref c 'id) 'type "function"
                                                             'function (hasheq 'name (hash-ref c 'name)
                                                                               'arguments (hash-ref c 'arguments))))))))
                    (cons 'tokens tokens)
                    (cons 'model mdl))))]))

(define (speak conn p args)
  (define b (body-of args))
  (define text (or (str b 'text) (raise-user-error 'diana "text is required")))
  (define-values (pcm rate ch bits mdl voice) (speak-pcm conn p text (str b 'voice)))
  (hasheq 'audio (b64 pcm) 'format "pcm_s16le" 'rate rate 'channels ch 'bits bits
          'characters (string-length text) 'model mdl 'voice voice))

(define (transcribe conn p args)
  (define b (body-of args))
  ;; a wake phrase or a quick check is not a voice note: not kept unless asked
  (define b* (if (hash-has-key? b 'keep_audio) b (hash-set b 'keep_audio #f)))
  (define-values (heard object-id) (transcript-of conn p b*))
  (unless heard (raise-user-error 'diana "audio is required"))
  (alist->hasheq (append (list (cons 'text heard)) (hasheq-maybe 'object_id object-id))))

;; ---- the Gemini-shaped routes --------------------------------------------------------
;;
;; The device already speaks Gemini's `generateContent`: it keeps its history in
;; Gemini's shape, writes its tool declarations in it, and parses Gemini's reply.
;; Answering in that shape leaves the firmware's conversation code untouched — it
;; changes where it connects, not what it says. The translation is here and only
;; here: contents become OpenAI messages on the way in, and the reply becomes a
;; Gemini candidate on the way out.
;;
;; Two of the device's own conventions are honoured on purpose. Its system prompt
;; asks the model to begin a reply to a voice message with `>> what was said`, and
;; the device takes the transcript from that line; here the platform transcribed
;; the audio itself, so it writes the line, and a line the model wrote as well is
;; dropped. And a function call is answered by a `functionResponse` carrying the
;; call's `id`, which this side minted.

;; "audio/L16;rate=16000" -> 16000; anything else -> 16000, the device's rate
(define (mime-rate mt)
  (define m (and (string? mt) (regexp-match #rx"rate=([0-9]+)" mt)))
  (if m (string->number (cadr m)) 16000))

(define (parts-of c) (let ([v (and (hash? c) (hash-ref c 'parts #f))]) (if (list? v) (filter hash? v) '())))

;; Gemini contents -> (values messages audio-part-or-#f). Only the LAST user turn
;; may carry audio: the device replaces an earlier one with its transcript.
(define (gemini->messages contents)
  (define cs (if (list? contents) (filter hash? contents) '()))
  (define last-i (sub1 (length cs)))
  (define audio #f)
  (define msgs
    (append*
     (for/list ([c (in-list cs)] [i (in-naturals)])
       (define role (hash-ref c 'role "user"))
       (define ps (parts-of c))
       (define text (string-join (for/list ([pt (in-list ps)] #:when (string? (hash-ref pt 'text #f)))
                                   (hash-ref pt 'text))
                                 "\n"))
       (for ([pt (in-list ps)] #:when (hash? (hash-ref pt 'inlineData #f)))
         (when (= i last-i) (set! audio (hash-ref pt 'inlineData))))
       (define fcalls (for/list ([pt (in-list ps)] #:when (hash? (hash-ref pt 'functionCall #f)))
                        (hash-ref pt 'functionCall)))
       (define fresps (for/list ([pt (in-list ps)] #:when (hash? (hash-ref pt 'functionResponse #f)))
                        (hash-ref pt 'functionResponse)))
       (cond
         [(equal? role "model")
          (define m (hasheq 'role "assistant" 'content text))
          (list (if (null? fcalls)
                    m
                    (hash-set m 'tool_calls
                              (for/list ([fc (in-list fcalls)] [n (in-naturals)])
                                (hasheq 'id (let ([id (hash-ref fc 'id #f)]) (if (string? id) id (format "call_~a" n)))
                                        'type "function"
                                        'function (hasheq 'name (hash-ref fc 'name "")
                                                          'arguments (jsexpr->string (hash-ref fc 'args (hasheq)))))))))]
         [(pair? fresps)
          (for/list ([fr (in-list fresps)] [n (in-naturals)])
            (hasheq 'role "tool"
                    'tool_call_id (let ([id (hash-ref fr 'id #f)]) (if (string? id) id (format "call_~a" n)))
                    'content (jsexpr->string (hash-ref fr 'response (hasheq)))))]
         [(and (string=? text "") (= i last-i) audio) '()]   ; the audio is added after it is heard
         [else (list (hasheq 'role "user" 'content text))]))))
  (values msgs audio))

(define (system-of b)
  (define t (string-join (for/list ([pt (in-list (parts-of (hash-ref b 'systemInstruction #f)))]
                                    #:when (string? (hash-ref pt 'text #f)))
                           (hash-ref pt 'text))
                         "\n"))
  (and (> (string-length (string-trim t)) 0) t))

;; the reply a model wrote may already begin with a `>>` line; the platform's own
;; transcript replaces it
(define (drop-heard-line text)
  (if (regexp-match? #rx"^[ \t]*>>" text)
      (let ([nl (regexp-match-positions #rx"\n" text)])
        (if nl (string-trim (substring text (cdar nl))) ""))
      text))

;; A local model copies the device's own conventions back into its words: a `>>`
;; marker straight after its ((mood|lang)) tag, or a stray `>>` (sometimes with
;; "(unclear)") at the end of a line. The device would speak those. The tag stays,
;; because the device reads it; the markers go and the words stay. Measured with
;; qwen2.5:7b on Diana's own prompt, 2026-12-08.
(define (tidy-reply text)
  (define after-tag
    (let ([m (regexp-match #px"^(\\s*\\(\\([^()]{0,24}\\)\\))[ \t]*>>[ \t]*(.*)$" text)])
      (if m (string-append (cadr m) " " (caddr m)) text)))
  (string-trim
   (regexp-replace* #px"(?m:[ \t]*>>[ \t]*(?:\\(unclear\\))?[ \t]*$)" after-tag "")))

(define (gemini-generate conn p args)
  (define b (body-of args))
  (define tools (normalize-tools (hash-ref b 'tools '())))
  (when (and (null? tools)
             (ormap (lambda (t) (and (hash? t) (or (hash-has-key? t 'google_search) (hash-has-key? t 'googleSearch))))
                    (let ([v (hash-ref b 'tools '())]) (if (list? v) v '()))))
    (raise-user-error 'diana "web search is not available on this backend"))
  (define-values (history audio) (gemini->messages (hash-ref b 'contents '())))
  (define-values (heard object-id)
    (if audio
        (transcript-of conn p (hasheq 'audio (hash-ref audio 'data "")
                                      'rate (mime-rate (hash-ref audio 'mimeType #f))))
        (values #f #f)))
  (define gc (let ([g (hash-ref b 'generationConfig (hasheq))]) (if (hash? g) g (hasheq))))
  (define temp (let ([t (hash-ref gc 'temperature 0.7)]) (if (real? t) t 0.7)))
  (define max-tokens (let ([m (hash-ref gc 'maxOutputTokens #f)]) (and (exact-positive-integer? m) m)))
  (define-values (text calls tokens)
    (cond
      [(and heard (string=? (string-trim heard) "")) (values "" '() 0)]
      [else
       (define wire (append (let ([s (system-of b)]) (if s (list (hasheq 'role "system" 'content s)) '()))
                            history
                            (if heard (list (hasheq 'role "user" 'content heard)) '())))
       (define-values (t c n _m) (answer! conn p wire tools temp #:max-tokens max-tokens))
       (values t c n)]))
  (define reply
    (cond
      [heard (string-append ">> " (if (string=? (string-trim heard) "") "(unclear)" (string-trim heard))
                            "\n" (tidy-reply (drop-heard-line text)))]
      [else (tidy-reply text)]))
  (define parts
    (append (if (string=? (string-trim reply) "") '() (list (hasheq 'text reply)))
            (for/list ([c (in-list calls)])
              (hasheq 'functionCall
                      (hasheq 'name (hash-ref c 'name) 'id (hash-ref c 'id)
                              'args (let ([v (with-handlers ([exn:fail? (lambda (_) (hasheq))])
                                               (string->jsexpr (hash-ref c 'arguments)))])
                                      (if (hash? v) v (hasheq))))))))
  (alist->hasheq
   (append (list (cons 'candidates
                       (list (hasheq 'content (hasheq 'role "model"
                                                      'parts (if (null? parts) (list (hasheq 'text "")) parts))
                                     'finishReason "STOP")))
                 (cons 'usageMetadata (hasheq 'totalTokenCount tokens)))
           (hasheq-maybe 'object_id object-id))))

;; WARM: load the model and have it read the system prompt and tools the device's
;; turns will send, so the next turn starts from a cached prefix. Measured with
;; qwen2.5:7b and Diana's 1,930-token prompt: a cold turn is 2.9 s (0.9 s to load,
;; 1.5 s to read the prompt), a warm one 0.6 s. ollama unloads an idle model after
;; five minutes and its OpenAI endpoint ignores `keep_alive`, so the device asks
;; for this when it wakes, while the person is still talking. One output token,
;; metered like any other model request.
(define (warm conn p args)
  (define b (body-of args))
  (define sys (or (system-of b) (str b 'system)))
  (unless sys (raise-user-error 'diana "warm needs the system prompt the turns will use"))
  (define tools (normalize-tools (hash-ref b 'tools '())))
  (define t0 (current-inexact-milliseconds))
  (define-values (_text _calls tokens mdl)
    (answer! conn p (list (hasheq 'role "system" 'content sys) (hasheq 'role "user" 'content "."))
             tools 0 #:max-tokens 1))
  (hasheq 'warmed #t
          'model (if (string? mdl) mdl 'null)
          'tokens tokens
          'ms (inexact->exact (round (- (current-inexact-milliseconds) t0)))))

;; A Kokoro voice is `<lang><gender>_<name>`. Gemini's voice names (`Leda`) mean
;; nothing to it, so one of those leaves the choice to the speech settings.
(define (speech-voice-of b)
  (define v (let* ([sc (hash-ref (let ([g (hash-ref b 'generationConfig (hasheq))]) (if (hash? g) g (hasheq)))
                                 'speechConfig (hasheq))]
                   [vc (and (hash? sc) (hash-ref sc 'voiceConfig #f))]
                   [pv (and (hash? vc) (hash-ref vc 'prebuiltVoiceConfig #f))])
              (and (hash? pv) (hash-ref pv 'voiceName #f))))
  (and (string? v) (regexp-match? #rx"^[a-z][a-z]_[a-z]" v) v))

(define (gemini-speak conn p args)
  (define b (body-of args))
  (define text (string-trim
                (string-join (for*/list ([c (in-list (let ([v (hash-ref b 'contents '())]) (if (list? v) v '())))]
                                         [pt (in-list (parts-of c))]
                                         #:when (string? (hash-ref pt 'text #f)))
                               (hash-ref pt 'text))
                             " ")))
  (when (string=? text "") (raise-user-error 'diana "text is required"))
  (define-values (pcm rate _ch _bits _m _v) (speak-pcm conn p text (speech-voice-of b)))
  (hasheq 'candidates
          (list (hasheq 'content
                        (hasheq 'role "model"
                                'parts (list (hasheq 'inlineData
                                                     (hasheq 'mimeType (format "audio/L16;codec=pcm;rate=~a" rate)
                                                             'data (b64 pcm)))))))))

;; lower case, letters and digits and apostrophes kept, everything else a space,
;; spaces collapsed. Character by character because a regexp class cannot hold
;; `\p{L}`, and a wake phrase in Japanese is letters too.
(define (plain-words s)
  (define kept (for/list ([c (in-string (string-downcase s))])
                 (if (or (char-alphabetic? c) (char-numeric? c) (char=? c #\')) c #\space)))
  (string-join (string-split (list->string kept))))

;; The device's wake-phrase check: the audio's words, lower case and without
;; punctuation, as its own prompt asks of Gemini. No chat model is called.
(define (gemini-transcribe conn p args)
  (define b (body-of args))
  (define-values (_h audio) (gemini->messages (hash-ref b 'contents '())))
  (unless audio (raise-user-error 'diana "audio is required"))
  (define-values (heard _o)
    (transcript-of conn p (hasheq 'audio (hash-ref audio 'data "")
                                  'rate (mime-rate (hash-ref audio 'mimeType #f))
                                  'keep_audio #f)))
  (define plain (plain-words heard))
  (hasheq 'candidates
          (list (hasheq 'content (hasheq 'role "model" 'parts (list (hasheq 'text plain)))
                        'finishReason "STOP"))))

;; ---- ask: a corpus, answered aloud ----------------------------------------------
;;
;; A CORPUS IS A KEY PREFIX (PATH-1), so "Diana knows about pickleball" is a
;; folder of the team's documents and nothing new in the schema. The scope is the
;; caller's: `passages-for` scans the caller's team and asks `can?` per document,
;; so membership decides what she can quote, exactly as it decides what search
;; shows. The prefix only narrows that further; it never widens it.
;;
;; THE RULES ARE HELP'S (HELP-15/16/22, one home in citations.rkt): a score floor
;; before the model is asked, every citation resolved against what was offered,
;; and an answer that cites everything it was shown has cited nothing. What
;; differs is the reader: a person LISTENING, so the answer is short and the
;; markers are taken out of what is spoken and kept for the page.

;; PROVISIONAL, as HELP-SCORE-FLOOR is: it answers "is anything in this corpus
;; near the question at all", not "is this the right passage", and it depends on
;; the embedding model. Measured on bge-m3 against the pickleball corpus; see
;; VAG-26.
(define ASK-SCORE-FLOOR 0.35)
(define ASK-PASSAGES 5)
(define ASK-HISTORY 6)

(define ASK-SYSTEM
  (string-join
   (list
    "You are Diana, a friendly voice assistant. You answer questions using ONLY the numbered passages given to you."
    ""
    "Rules:"
    "- Answer from the passages. Do not use anything you know from elsewhere."
    "- Your answer will be spoken aloud: one to three short sentences, plain words,"
    "  no lists, no markdown, no headings, no emoji."
    "- After each sentence, cite the passage it came from by its number in square brackets, like [2]."
    "- If the passages do not answer the question, say plainly that your documents do not cover it,"
    "  and cite nothing. Do not guess."
    "- Answer in the same language as the question.")
   "\n"))

;; "pickleball", "/pickleball", "pickleball/" all name one corpus: "pickleball/".
;; The trailing slash is what stops `pickle` from also meaning `pickleball/`.
;; Refused when empty — the whole team is not a corpus — or when it could not be
;; a key prefix at all.
(define (corpus-prefix v)
  (define s (and (string? v) (string-trim (string-trim v) "/" #:right? #f)))
  (unless (and s (> (string-length s) 0))
    (raise-user-error 'diana "corpus is required: the key prefix of the documents to answer from, like pickleball/"))
  (define c (if (regexp-match? #rx"/$" s) s (string-append s "/")))
  (unless (and (<= (string-length c) 200)
               (not (regexp-match? #px"(^|/)\\.\\.(/|$)" c))
               (for/and ([ch (in-string c)]) (and (char>=? ch #\space) (not (char=? ch #\\)))))
    (raise-user-error 'diana "corpus is not a key prefix: ~a" (substring c 0 (min 60 (string-length c)))))
  c)

;; THE PASSAGES MUST FIT THE MODEL'S WINDOW, AND JAPANESE IS WHY THIS IS NOT A
;; CONSTANT. A passage is a chunk of about 1,024 characters: some 260 tokens of
;; English and close to 1,024 of Japanese, which runs near one token per character
;; (CHUNK-2). Five Japanese passages plus the instructions overflow a 4,096-token
;; window, and the model server drops what does not fit OLDEST FIRST, so the
;; instructions go and the answer comes back wrong (#231). So passages are kept in
;; score order while the prompt's estimate, with room for the reply, still fits;
;; the best passage is always kept. The estimate counts a CJK character as one
;; token and anything else as a quarter, the rate extract-window-chars solves with.
(define ASK-REPLY-TOKENS 300)
(define ASK-WIRE-RESERVE 128)     ; role markers and the wire's own overhead

(define (prompt-token-estimate s)
  (define cjk (for/sum ([c (in-string s)]) (if (cjk-char? c) 1 0)))
  (+ cjk (quotient (+ (- (string-length s) cjk) 3) 4)))

(define (fit-passages question history passages #:context [ctx (model-context)])
  (define fixed (+ (prompt-token-estimate ASK-SYSTEM)
                   (for/sum ([m (in-list history)]) (prompt-token-estimate (hash-ref m 'content "")))
                   ASK-REPLY-TOKENS ASK-WIRE-RESERVE))
  (let loop ([kept '()] [rest passages])
    (cond
      [(null? rest) (reverse kept)]
      [else
       (define try (reverse (cons (car rest) kept)))
       (if (or (null? kept) (<= (+ fixed (prompt-token-estimate (compose-ask question try))) ctx))
           (loop (cons (car rest) kept) (cdr rest))
           (reverse kept))])))

;; WHICH VOICE SPEAKS THE ANSWER. A caller that names a voice gets it. Otherwise a
;; reply that is mostly Japanese or Chinese script is spoken with
;; TMACH_SPEECH_VOICE_JA when one is set: the instance's default voice is usually
;; an English one, and an English voice given Japanese text spells it out for
;; twenty seconds instead of saying it. Unset, the default voice speaks everything,
;; as before. #f means "the instance default".
(define (cjk-script-char? c)
  (define n (char->integer c))
  (or (<= #x3040 n #x30FF) (<= #x3400 n #x9FFF)))

(define (mostly-cjk? s)
  (define chars (for/list ([c (in-string s)] #:unless (or (char-whitespace? c) (char-punctuation? c))) c))
  (and (pair? chars)
       (> (* 3 (for/sum ([c (in-list chars)]) (if (cjk-script-char? c) 1 0))) (length chars))))

(define (answer-voice requested spoken)
  (or requested
      (and (mostly-cjk? spoken) (tmach-env "SPEECH_VOICE_JA"))))

;; The user message: the question and the numbered passages, each with its key.
;;
;; A QUESTION WITH KANA ENDS WITH AN INSTRUCTION TO ANSWER IN JAPANESE. The
;; system prompt already says "answer in the same language as the question", and
;; qwen2.5:7b still answers a Japanese question over Japanese passages in Chinese
;; on some runs (VAG-25), more often the more context it is given. Kana is the
;; test because kanji alone is also Chinese.
(define (kana? s)
  (for/or ([ch (in-string s)]) (<= #x3040 (char->integer ch) #x30FF)))

(define (compose-ask question passages)
  (string-join
   (append (list (format "Question: ~a" question) "" "Passages:")
           (for/list ([x (in-list passages)] [i (in-naturals 1)])
             (format "~a. [~a]\n~a" i (hash-ref x 'key) (string-trim (hash-ref x 'text))))
           (if (kana? question) (list "" "日本語で答えてください。") '()))
   "\n"))

;; What is spoken: the answer without its citation markers, which a listener
;; cannot use and a speech model would read out as "bracket two".
(define (spoken-text text)
  (string-trim (regexp-replace* #px"[ \t]+([.,;:!?])"
                                (regexp-replace* #px"[ \t]*\\[[^\\]\\[]*\\]" text "")
                                "\\1")))

;; The history a page sends back: role and content only, the last few turns, so a
;; follow-up ("and in doubles?") reads as one. Nothing else in a message is passed
;; to the model, so a page cannot smuggle a system prompt in through it.
(define (ask-history b)
  (define v (hash-ref b 'messages '()))
  (define ok
    (for/list ([m (in-list (if (list? v) v '()))]
               #:when (and (hash? m) (member (hash-ref m 'role #f) '("user" "assistant"))
                           (string? (hash-ref m 'content #f))))
      (hasheq 'role (hash-ref m 'role) 'content (hash-ref m 'content))))
  (if (> (length ok) ASK-HISTORY) (list-tail ok (- (length ok) ASK-HISTORY)) ok))

;; THE ENTITIES AN ANSWER TALKS ABOUT, so the signed-in page can link each one
;; to its picture on the Knowledge tab: `answer-entities`, in graph.rkt, over the
;; entities the knowledge graph recorded on the CITED documents.
;; The impure half: the candidates from the cited documents. A link is a
;; convenience beside the answer, so a failure here costs the links and never
;; the answer — and nothing is asked when nothing was cited.
(define (cited-entities conn p text citations)
  (with-handlers ([exn:fail? (lambda (e) (eprintf "diana: entity links skipped: ~a\n" (exn-message e)) '())])
    (answer-entities
     text
     (for*/list ([c (in-list citations)]
                 [on (in-value (kg-entities-on conn p (hash-ref c 'object_id)))]
                 #:when on
                 [e (in-list (hash-ref on 'entities))])
       e))))

(define (ms-since t0) (inexact->exact (round (- (current-inexact-milliseconds) t0))))

;; ---- the graph turn (graph.rkt holds the rules) ---------------------------------

;; Before the answer: the focus a page pinned (a clicked node), else an entity the
;; question names among those on the retrieved documents, else the focus the page
;; sent back from the previous turn. A failure here costs the graph, never the
;; answer.
(define (pre-answer-focus conn p b question found)
  (with-handlers ([exn:fail? (lambda (e) (eprintf "diana: graph focus skipped: ~a\n" (exn-message e))
                               (values #f #f))])
    (define sent (visible-focus conn p (str b 'focus)))
    (define pinned (and sent (flag b 'focus_pin #f) sent))
    (define named
      (and (not pinned)
           (let* ([cands (passage-candidates conn p found)]
                  [hit (answer-entities question cands)])
             (and (pair? hit) (best-visible conn p (car hit) cands)))))
    (choose-focus #:pinned pinned #:named named #:kept sent)))

;; Of the candidates sharing `hit`'s name, the visible one with the most relations.
(define (best-visible conn p hit cands)
  (best-connected (filter values (for/list ([c (in-list (same-name hit cands))])
                                   (visible-focus conn p (hash-ref c 'id))))))

;; A COMMAND, answered from the graph (graph.rkt's `graph-command`). -> (values
;; spoken-text graph-or-#f). The page sends `focus`, `previous` (the entity Back
;; returns to) and `hops`; nothing here asks the model.
(define (command-turn conn p b question cmd prefix)
  (define ja? (kana? question))
  (define sent (visible-focus conn p (str b 'focus)))
  (define hops (graph-hops (hash-ref b 'hops 1)))
  (define (tagged g f reason)
    (and g (hash-set* g 'reason reason 'name (hash-ref f 'name) 'type (hash-ref f 'type))))
  (case (car cmd)
    [(back)
     (define prev (visible-focus conn p (str b 'previous)))
     (if prev
         (values (if ja? (format "~aに戻ります。" (hash-ref prev 'name)) (format "Back to ~a." (hash-ref prev 'name)))
                 (tagged (focus-graph conn p (hash-ref prev 'id) hops) prev "back"))
         (values (if ja? "戻る先がありません。" "There is nowhere to go back to.") #f))]
    [(hops)
     (define want (cadr cmd))
     (if sent
         (values (if ja?
                     (format "~aから~aステップ先まで表示します。" (hash-ref sent 'name) want)
                     (format "Showing ~a from ~a." (if (= want 2) "two steps out" "one step out") (hash-ref sent 'name)))
                 (tagged (focus-graph conn p (hash-ref sent 'id) want) sent "kept"))
         (values (if ja? "まず何かについて質問してください。" "Ask me about something first, then I can widen the picture.") #f))]
    [(connections)
     ;; the entity asked about: one the current picture shows, else one on the
     ;; documents a search finds for the question, else the current focus
     (define shown
       (if sent
           (let ([g (focus-graph conn p (hash-ref sent 'id) hops)]) (if g (hash-ref g 'nodes) '()))
           '()))
     (define (pick cands)
       (define hit (answer-entities question cands))
       (and (pair? hit) (best-visible conn p (car hit) cands)))
     (define target
       (or (pick shown)
           (pick (passage-candidates conn p
                                     (hash-ref (as-refusal (lambda () (passages-for conn p question
                                                                                    #:limit ASK-PASSAGES #:prefix prefix)))
                                               'passages)))
           sent))
     (define g (and target (focus-graph conn p (hash-ref target 'id) hops)))
     (if g
         (values (connections-text g #:japanese? ja?)
                 (tagged g target (if (eq? target sent) "kept" "named")))
         (values (if ja? "知識グラフにそれに当たるものが見つかりません。"
                     "I can't find that in the knowledge graph.")
                 #f))]
    [else (error 'diana "unknown graph command ~a" (car cmd))]))

;; The first retrieved passage, then the graph's facts, then the rest: the facts
;; are worth more than the fourth passage and less than the best one, and
;; `fit-passages` keeps from the front.
(define (with-facts found facts)
  (if (null? found) '() (append (list (car found)) facts (cdr found))))

;; After the answer: the focus already chosen, else the first entity the answer
;; names; and that focus's neighbourhood as nodes and edges.
(define (turn-graph conn p b pre reason linked)
  (with-handlers ([exn:fail? (lambda (e) (eprintf "diana: graph skipped: ~a\n" (exn-message e)) #f)])
    (define-values (f r)
      (if pre
          (values pre reason)
          (choose-focus #:answer (and (pair? linked) (best-visible conn p (car linked) linked)))))
    (define g (and f (focus-graph conn p (hash-ref f 'id) (hash-ref b 'hops 1))))
    (and g (hash-set* g 'reason r 'name (hash-ref f 'name) 'type (hash-ref f 'type)))))

;; ONE answer for both doors. `p` is the caller on the signed-in route and the
;; publisher on the public one; `admit-object?` is the public door's extra rule
;; (only documents that are not private) and lets everything through here.
;; Audio is never kept for an `ask`: a question to a corpus is not a voice note.
;; WHAT IS SPOKEN WITH THE ANSWER (VAG-37). By default the whole answer, as one
;; WAV. A page that sends `speak_first: true` gets only the first piece spoken
;; (speech.rkt decides where pieces end) and the rest back as text in
;; `spoken_rest`, with the voice that spoke, so it can fetch each piece from
;; /speak while the one before it plays. Synthesis, not the model, was the slow
;; half of a reply, so this is what lets a listener hear something sooner.
;; The voice is chosen from the WHOLE answer, so every piece sounds the same.
(define (speech-entries conn p b spoken)
  (cond
    [(not (and (flag b 'speak #t) (> (string-length spoken) 0))) '()]
    [else
     (define first? (flag b 'speak_first #f))
     (define pieces (if first? (speech-chunks spoken) '()))
     (define now (if (pair? pieces) (car pieces) spoken))
     (define-values (pcm rate _c _b _m vc)
       (as-refusal (lambda () (speak-pcm conn p now (answer-voice (str b 'voice) spoken)))))
     (append (list (cons 'audio (b64 (pcm->wav pcm rate))) (cons 'audio_format "wav"))
             (if first?
                 (list (cons 'spoken_rest (if (pair? pieces) (cdr pieces) '()))
                       (cons 'voice (if (string? vc) vc 'null)))
                 '()))]))

(define (ask-corpus conn p b #:prefix prefix #:admit-object? [admit? (lambda (_) #t)]
                    ;; the signed-in page links the entities an answer names to the console's
                    ;; Knowledge tab; the public door has no console to link to, so it asks for none
                    #:entities? [entities? #f]
                    ;; and walks the graph with the conversation (graph.rkt); the public door does not
                    #:graph? [graph? #f])
  (define t0 (current-inexact-milliseconds))
  (define-values (heard _o) (transcript-of conn p (hash-set b 'keep_audio #f)))
  (define t-heard (ms-since t0))
  (define question (string-trim (or heard (str b 'text) "")))
  (define history (ask-history b))
  (define base (append (hasheq-maybe 'transcript heard) (list (cons 'corpus prefix))))
  ;; a spoken command moves through the graph without asking the documents; if
  ;; handling one fails, the utterance is answered as an ordinary question
  (define cmd (and graph? (not (string=? question "")) (graph-command question)))
  (define done
    (and cmd
         (with-handlers ([exn:fail? (lambda (e) (eprintf "diana: graph command skipped: ~a\n" (exn-message e)) #f)])
           (call-with-values (lambda () (command-turn conn p b question cmd prefix)) cons))))
  (cond
    [(string=? question "")
     (if heard
         (alist->hasheq (append base (list (cons 'answer "") (cons 'heard_nothing #t))))
         (raise-user-error 'diana "send audio or text"))]
    [done
     (define text (car done))
     (define graph (cdr done))
     (define spoken (if (kana? question) text (spoken-graph-text text)))
     (define t3 (current-inexact-milliseconds))
     (define speech (speech-entries conn p b spoken))
     (alist->hasheq
      (append base
              (list (cons 'question question)
                    (cons 'answer text)
                    (cons 'spoken spoken)
                    (cons 'command (symbol->string (car cmd)))
                    (cons 'citations '())
                    (cons 'reason 'null)
                    (cons 'top_score 'null)
                    (cons 'passages 0)
                    (cons 'tokens 0)
                    (cons 'model 'null)
                    (cons 'entities '())
                    (cons 'graph_facts 0)
                    (cons 'timings (hasheq 'transcribe t-heard 'retrieve 0 'answer 0 'speak (ms-since t3))))
              (if graph (list (cons 'graph graph)) '())
              speech))]
    [else
     ;; retrieval reads the previous question as well, so a follow-up that names
     ;; nothing ("and in doubles?") still finds the passages it is about
     (define prev (for/last ([m (in-list history)] #:when (equal? (hash-ref m 'role) "user"))
                    (hash-ref m 'content)))
     (define t1 (current-inexact-milliseconds))
     (define rep (as-refusal (lambda ()
                               (passages-for conn p (if prev (string-append prev "\n" question) question)
                                             #:limit ASK-PASSAGES #:prefix prefix))))
     (define found (filter (lambda (x) (admit? (hash-ref x 'object_id))) (hash-ref rep 'passages)))
     (define-values (pre-focus pre-reason)
       (if graph? (pre-answer-focus conn p b question found) (values #f #f)))
     (define facts
       (if pre-focus
           (graph-passages (hash-ref pre-focus 'name) (hash-ref pre-focus 'relations '()) #:prefix prefix)
           '()))
     (define ps (fit-passages question history (with-facts found facts)))
     (define top (and (pair? ps) (hash-ref (car ps) 'score)))
     (define t-found (ms-since t1))
     (define t2 (current-inexact-milliseconds))
     (define-values (text reason citations tokens mdl)
       (cond
         [(not (floor-admits? top ASK-SCORE-FLOOR))
          (values "I don't have anything about that in my documents." "nothing-relevant" '() 0 'null)]
         [else
          (define wire (append (list (hasheq 'role "system" 'content ASK-SYSTEM))
                               history
                               (list (hasheq 'role "user" 'content (compose-ask question ps)))))
          (define-values (t _calls tok m) (answer! conn p wire (quote ()) 0 #:max-tokens 300))
          (define offered (for/list ([x (in-list ps)]) (hash-ref x 'key)))
          (define verdict (verify-citations t offered))
          (define kept (hash-ref verdict 'kept))
          (values t (hash-ref verdict 'reason) 
                  (for/list ([k (in-list kept)])
                    ;; a document's own passage before the graph's facts from it
                    (define x (or (for/first ([x (in-list ps)]
                                              #:when (and (equal? (hash-ref x 'key) k) (not (hash-ref x 'graph #f))))
                                    x)
                                  (for/first ([x (in-list ps)] #:when (equal? (hash-ref x 'key) k)) x)))
                    (hasheq 'key k 'object_id (hash-ref x 'object_id)
                            'score (hash-ref x 'score)
                            'excerpt (let ([s (string-trim (hash-ref x 'text))])
                                       (if (> (string-length s) 240) (string-append (substring s 0 240) "…") s))))
                  tok (if (string? m) m 'null))]))
     (define t-answered (ms-since t2))
     (define spoken (spoken-text text))
     (define linked (if (or entities? graph?) (cited-entities conn p text citations) '()))
     (define graph (and graph? (turn-graph conn p b pre-focus pre-reason linked)))
     (define t3 (current-inexact-milliseconds))
     (define speech (speech-entries conn p b spoken))
     (alist->hasheq
      (append base
              (list (cons 'question question)
                    (cons 'answer text)
                    (cons 'spoken spoken)
                    (cons 'citations citations)
                    (cons 'reason (or reason 'null))
                    (cons 'top_score (or top 'null))
                    (cons 'passages (length (filter (lambda (x) (not (hash-ref x 'graph #f))) ps)))
                    (cons 'tokens tokens)
                    (cons 'model mdl)
                    (cons 'timings (hasheq 'transcribe t-heard 'retrieve t-found 'answer t-answered
                                           'speak (ms-since t3))))
              (if entities? (list (cons 'entities linked)) '())
              (if graph?
                  (list (cons 'graph_facts (length (filter (lambda (x) (hash-ref x 'graph #f)) ps))))
                  '())
              (if graph (list (cons 'graph graph)) '())
              speech))]))

;; Where a kept recording goes. Diana's own recordings are transcribed and so
;; searchable, but they are what people said to her, not a collection to ask
;; about, so the folder list does not count them.
(define RECORDINGS "voice/diana/")

;; THE FOLDERS A PAGE MAY OFFER: the caller's top-level folders (`repo-prefixes`,
;; which shows a folder only when the caller may read something in it) that hold
;; at least one document with embedded text on its current version, since only
;; those can answer a question. The count is a count, not a list: the folder's
;; name is already visible to this caller.
(define (corpus-documents conn p prefix)
  (define n (query-value conn
              (string-append "SELECT COUNT(DISTINCT o.id) FROM repo_chunks c "
                             "JOIN repo_objects o ON o.id = c.object_id AND o.current_version_id = c.version_id "
                             "WHERE o.team_id = ? AND o.deleted_at IS NULL AND o.key " LIKE-ESCAPED
                             " AND o.key NOT " LIKE-ESCAPED)
              (principal-team-id p) (prefix-pattern prefix) (prefix-pattern RECORDINGS)))
  (if (exact-integer? n) n (or (string->number (format "~a" n)) 0)))

(define (corpora conn p args)
  (hasheq 'corpora
          (for*/list ([f (in-list (hash-ref (repo-prefixes conn p) 'prefixes))]
                      [n (in-value (corpus-documents conn p (hash-ref f 'prefix)))]
                      #:when (> n 0))
            (hasheq 'name (hash-ref f 'name) 'prefix (hash-ref f 'prefix) 'documents n))))

(define (ask conn p args)
  (define b (body-of args))
  (ask-corpus conn p b #:prefix (corpus-prefix (hash-ref b 'corpus #f)) #:entities? #t #:graph? #t))

(define routes
  (list (list "POST" "/turn" "chat:use" turn
              "One turn: a recording or text, the device's history and tools; answers text and tool calls.")
        (list "POST" "/speak" "chat:use" speak
              "Speak text with the configured speech model; answers base64 16-bit PCM and its rate.")
        (list "POST" "/transcribe" "chat:use" transcribe
              "Transcribe a recording without calling the chat model.")
        (list "GET" "/corpora" "chat:use" corpora
              "The caller's top-level folders that hold searchable documents, each with how many, for the voice page's folder list.")
        (list "POST" "/ask" "chat:use" ask
              "A spoken or typed question answered from one corpus of the team's documents (a key prefix), with citations and the answer spoken.")
        (list "POST" "/warm" "chat:use" warm
              "Load the model and have it read the device's system prompt and tools (systemInstruction or system), so the next turn starts warm.")
        (list "POST" "/gemini/generate" "chat:use" gemini-generate
              "The turn in Gemini's generateContent shape, for a device that already speaks it; a voice message's transcript leads the reply as a >> line.")
        (list "POST" "/gemini/speak" "chat:use" gemini-speak
              "Speech in the shape of Gemini's TTS reply: one inlineData part of 16-bit PCM.")
        (list "POST" "/gemini/transcribe" "chat:use" gemini-transcribe
              "A recording's words in Gemini's reply shape, lower case and without punctuation; no chat model is called.")))
