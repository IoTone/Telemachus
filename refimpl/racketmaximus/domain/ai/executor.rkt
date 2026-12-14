#lang racket/base

;; #128 job 2: operator-facing variables are read through ONE accessor,
;; which tries TMACH_<name> and falls back to TELEMACHUS_<name>.
(require (only-in "../net/remote-detail.rkt" remote-detail)
         (only-in "../../config.rkt" tmach-env))

;; domain/ai/executor.rkt — the local-model executor (data plane). Calls an
;; OpenAI-compatible chat endpoint (llama-server / ollama / vLLM / …) configured
;; by env, and reports actual token usage for metering. When no model is
;; configured it FALLS BACK to a deterministic simulated reply, so the platform
;; is demoable with or without a model running.
;;
;;   TELEMACHUS_MODEL_URL  e.g. http://127.0.0.1:11434/v1/chat/completions
;;   TELEMACHUS_MODEL      model name (default "local")
;;   TELEMACHUS_MODEL_KEY  bearer token (optional)
;;
;; The scheduler/governor wraps `run-chat`, so real model latency queues behind
;; the per-team concurrency cap exactly like the simulated job did.

(require racket/string
         ;; `jsexpr->string` — `prompt-chars` counts the EXTRAS as the JSON they
         ;; are serialized into, which is literally what crosses the wire.
         json
         "../agent/llm.rkt"             ; http-post-json / http-post-data, sanitize-wire-messages
                                        ; + exn:fail:model-retryable's reason, which
                                        ; is what makes the log's error kind honest
         "content.rkt"                  ; content->text, response formats (issue #18)
         "../exec/federation.rkt"       ; executor-config — route to a named backend
         ;; a model server's failure is named, not a 500 (upstream-fault.rkt)
         (only-in "../tools/faults.rkt" raise-misconfigured)
         "upstream-fault.rkt"
         ;; #91 req 3: where this request is going, and what that backend has
         ;; been declared to do with it. PURE — no database reaches this module.
         "egress.rkt")

(provide ;; provider-detail and its cap are exported FOR test/requestlog-tests.rkt
         ;; (#186, SEC-8): the three seams that call it each need a live socket,
         ;; so the rule itself is only reachable directly. An export with a test
         ;; behind it is not an over-wide export (#110 r4).
         provider-detail PROVIDER-DETAIL-MAX
         ;; …and the composer that names a model server's failure, FOR
         ;; test/model-endpoint-errors-tests.rkt, for the same reason.
         raise-endpoint-http seam-for
         model-configured? model-info chat-simulated? run-chat run-chat-stream parse-chat-response estimate-tokens
         ;; The worker's result shaping, exported so a test can prove the finish reason travels
         ;; without a socket: a cut reply parses like a complete one, so the provider's word is
         ;; the only witness there is.
         chat-result
         model-name pull-router
         model-request-logger log-model-request! transport-error-kind
         egress-policy egress-refusal
         model-exchange response-tokens
         ;; #231: the context budget and the truncation detector. Exported
         ;; because `translate!` enforces the budget on its own input before it
         ;; spends anything, the endpoint reports it so the console can show it,
         ;; and the detector is only reachable directly (every caller of it
         ;; needs a live socket) — an export with a test behind it is not an
         ;; over-wide export (#110 r4).
         model-context max-input-chars prompt-chars prompt-truncated? truncation-message
         CONTEXT-DEFAULT CONTEXT-RESERVE
         embed-exchange embed-configured? embed-model embedding-vectors embedding-tokens
         ;; #192: the THIRD seam. Audio in, text out, over the OpenAI-compatible
         ;; `/v1/audio/transcriptions` shape — its own endpoint and its own model
         ;; name, for EMB-1's reason twice over (a transcription model is neither
         ;; a chat model nor an embedding one).
         transcribe-exchange transcribe-configured? transcribe-model
         transcription-text multipart-body
         ;; VAG-5: text to speech, the fourth seam, OpenAI's `/v1/audio/speech`
         speak-exchange speech-configured? speech-model speech-voice)

;; PULL-5: a named executor that is not a push backend may be a PULL executor. The
;; server installs a router (name messages temperature response-format) -> (cons
;; reply tokens) that enqueues an infer.chat sub-job and waits; executor.rkt knows
;; nothing of the database. #f for a name the router does not own.
;; FOUR ARGUMENTS, and the reason arrives as a FOURTH LIST ELEMENT instead of a fifth parameter:
;; the caller cannot hand a box to a router it does not control, and a router that answers three
;; elements (a test's stub, an older one) must keep working, so the arity is what stays still.
(define pull-router (box (lambda (name msgs temp rf) #f)))

;; RED-17: the model-request log (issue #91 requirement 3). This module writes no
;; rows — the same reason `pull-router` above is a box — so `server/main.rkt`
;; installs a writer that knows the connection and the principal, and until it
;; does, nothing is logged and nothing fails.
;;
;; (executor transport operation model endpoint messages tokens status
;;  error-kind http-status ms) -> void
;;
;; EVERY KEYWORD THE REAL WRITER TAKES MUST BE HERE, with the same default.
;; This no-op is what runs in every unit test that does not install a writer, so
;; a keyword added to the real one and forgotten here fails only in the tests
;; that exercise the new path — which is exactly where it looks like a defect in
;; the new path.
(define model-request-logger
  (box (lambda (#:executor e #:transport t #:model m #:endpoint u #:messages msgs
                #:tokens tok #:status st #:error-kind ek #:http-status hs
                #:job-id [jid #f] #:operation [op "chat"] #:ms ms)
         (void))))

;; A FAILURE HERE NEVER FAILS THE MODEL CALL — the trigger seam's rule. An
;; unwritable log is an operational problem; losing somebody's answer is theirs.
(define (log-model-request! #:executor executor #:transport transport #:model [model #f]
                            #:endpoint [endpoint #f] #:messages [msgs '()]
                            #:tokens [tokens #f] #:status status
                            #:error-kind [error-kind #f] #:http-status [http-status #f]
                            #:job-id [job-id #f]
                            #:operation [operation "chat"]
                            #:ms [ms #f])
  ;; `exn:fail?`, NOT a catch-all: a break must pass through. The model deadline
  ;; shuts its request's custodian down and the shutdown drain stops the server
  ;; with one, and a logger that swallowed either would turn a stop into a hang.
  (with-handlers ([exn:fail? (lambda (e)
                               (eprintf "model-request log: ~a\n" (exn-message e))
                               (void))])
    ((unbox model-request-logger)
     #:executor executor #:transport transport #:model model #:endpoint endpoint
     #:messages msgs #:tokens tokens #:status status #:error-kind error-kind
     #:http-status http-status #:job-id job-id #:operation operation #:ms ms)))

;; RED-26: the per-org executor policy (issue #91 requirement 4). A box for the
;; reason `pull-router` and `model-request-logger` above are boxes — the policy
;; lives in two `instance_settings` documents and this module has no connection —
;; and until `server/main.rkt` installs one, nothing is refused.
;;
;; (executor endpoint document) -> #f to allow, or a sentence to refuse with.
(define egress-policy
  (box (lambda (#:executor e #:endpoint u #:document d) #f)))

;; The ONE gate the three transports share, so a policy cannot reach two of them
;; and miss the third. RED-16 is the reason that is a real risk rather than a
;; tidiness argument: `model-exchange` is not the only place content leaves, its
;; own header notwithstanding, and `content-logging-refusal` had to be written
;; into all three by hand one requirement ago.
;;
;; A POLICY THAT CANNOT BE READ REFUSES. That is the opposite of
;; `log-model-request!` two definitions above, which swallows its own failures,
;; and deliberately: a log that does not write costs an operator a record, while
;; a control that does not run costs somebody their document. So an unreadable
;; policy is a refusal naming itself — and it can only be reached by a request
;; that carries a LABEL, because an unlabelled one never asks, which keeps a
;; broken database from stopping every model call on the instance.
(define (egress-refusal executor endpoint)
  (or (content-logging-refusal executor endpoint)
      (let ([doc (current-egress-document)])
        (and doc (hash-ref doc 'label #f)
             (with-handlers ([exn:fail?
                              (lambda (ex)
                                (format (string-append
                                         "the executor policy for label ~a could not be read, "
                                         "so this request is refused: ~a")
                                        (hash-ref doc 'label #f) (exn-message ex)))])
               ((unbox egress-policy)
                #:executor executor #:endpoint endpoint #:document doc))))))

(define (ms-since start) (inexact->exact (round (- (current-inexact-milliseconds) start))))

;; Which of RED-19's short labels a transport failure is. `llm.rkt` already
;; separates these for its own retry decision (PULL-14 reads the same seam), so
;; the log inherits the classification rather than guessing from a message — and
;; every label the vocabulary declares is one something actually produces, which
;; is the half of #113 a declaration on its own never keeps.
;;
;;   a stalled stream IS a timeout from the operator's side: the remedy is the
;;   same, and a fifth label for it would be a distinction with no reader.
;; PROVIDER-SUPPLIED-DETAIL, BOUNDED — and it was spelled three times (#186,
;; SEC-8). Each of the three seams below formatted `(hash-ref resp 'error)` whole
;; into its refusal, which then lands in a sealed `jobs.error` AND, since #123
;; routed every unhandled message to stderr, in the container log.
;;
;; The detail STAYS, deliberately, where bind.rkt's operands did not: there the
;; value was content the caller already held and the TYPE was the information,
;; whereas here the provider's own `error.message` ("invalid_api_key", "model not
;; found", "context length exceeded") is the single most useful thing an operator
;; has for a backend that will not answer, and dropping it would make a
;; misconfiguration opaque. What was never bounded is its LENGTH: an OpenAI-shaped
;; gateway that echoes the request back inside that field — and FEED-6 records
;; that many of them do, credential and all — would put a whole prompt in both
;; copies. A cap bounds the exposure without removing the diagnostic, which is
;; the trade a type name cannot make for a field whose text IS the answer.
(define PROVIDER-DETAIL-MAX 400)
;; SEC-12: the bound and the PRINTABILITY are one rule with four askers, and
;; this one used to have only half of it. The output reaches an exception
;; message, so it reaches a sealed `error` column AND stderr — the copy #83 r4
;; names as the one most likely to be read by a person — which means a remote
;; provider that put a CRLF and a plausible line in its own `error` string was
;; writing into this instance's container log. `mail/transport.rkt` had the
;; answer in another subsystem's vocabulary the whole time.
;;
;; The OpenAI shape is `{"error": {"message": …, "type": …}}`, which ollama,
;; llama.cpp and vLLM all answer with, so the MESSAGE is the detail when there is
;; one. Formatting the whole object printed a Racket hash (`#hasheq((code .
;; null) (message . …))`) into the sentence an operator reads.
(define (provider-detail resp)
  (define e (hash-ref resp 'error #f))
  (define said (if (and (hash? e) (string? (hash-ref e 'message #f))) (hash-ref e 'message) e))
  (remote-detail said #:max PROVIDER-DETAIL-MAX))

;; ---- what a model server's failure is called (upstream-fault.rkt) ----------
;; One composer for the three seams (chat, embeddings, transcription) and the
;; stream, so "the server has no model called X" is worded once and names the
;; right variable for the seam that sent it. `seam` is a hash:
;;   'what   "model" | "embedding" | "transcription"   (the message's prefix)
;;   'url    'model  'key   the operator variables that configure it
;;   'named? did the operator name a model, or was a placeholder sent
;;   'path   the URL path an OpenAI-compatible server answers on
;; The prefix "<what> endpoint returned HTTP <n>: <detail>" is kept exactly, and
;; test/pull-smoke.sh asserts it on a failed job.
(define (seam-for what)
  (case what
    [("model") (hasheq 'what "model" 'url "TMACH_MODEL_URL" 'model "TMACH_MODEL"
                       'key "TMACH_MODEL_KEY" 'named? (and (tmach-env "MODEL") #t)
                       'path "/v1/chat/completions")]
    [("embedding") (hasheq 'what "embedding" 'url "TMACH_EMBED_URL" 'model "TMACH_EMBED_MODEL"
                           'key "TMACH_EMBED_KEY" 'named? (and (tmach-env "EMBED_MODEL") #t)
                           'path "/v1/embeddings")]
    [("speech") (hasheq 'what "speech" 'url "TMACH_SPEECH_URL" 'model "TMACH_SPEECH_MODEL"
                        'key "TMACH_SPEECH_KEY" 'named? (and (tmach-env "SPEECH_MODEL") #t)
                        'path "/v1/audio/speech")]
    [else (hasheq 'what "transcription" 'url "TMACH_TRANSCRIBE_URL" 'model "TMACH_TRANSCRIBE_MODEL"
                  'key "TMACH_TRANSCRIBE_KEY" 'named? (and (tmach-env "TRANSCRIBE_MODEL") #t)
                  'path "/v1/audio/transcriptions")]))

;; A model name is the first thing a server checks, and every OpenAI-compatible
;; server says so in words: ollama `model 'local' not found`, llama.cpp and vLLM
;; `The model `x` does not exist`. A 404 WITHOUT that is a wrong path.
(define (mentions-model? detail) (regexp-match? #rx"(?i:model)" detail))

;; -> never returns. `executor` is a named backend, whose configuration lives on
;; its executor row rather than in the environment, so the advice names it.
(define (raise-endpoint-http who seam code detail mdl #:executor [executor #f])
  (define what (hash-ref seam 'what))
  (define head (format "~a endpoint returned HTTP ~a: ~a" what code detail))
  (define (misconfigured hint) (raise-misconfigured who (string-append head ". " hint)))
  (cond
    [(and (memv code '(400 404)) (mentions-model? detail))
     (misconfigured
      (cond
        [executor (format "The server behind executor ~a has no model named \"~a\"; check the model that executor is configured with." executor mdl)]
        [(hash-ref seam 'named?)
         (format "The server has no model named \"~a\"; set ~a to a model it serves (for ollama, one that `ollama list` shows)." mdl (hash-ref seam 'model))]
        [else
         (format "~a is not set, so the placeholder name \"~a\" was sent; set it to a model the server serves (for ollama, one that `ollama list` shows)." (hash-ref seam 'model) mdl)]))]
    ;; 405 is what a server answers a POST to a path that exists for GET only,
    ;; which is the base URL — the commonest way to get this setting wrong
    [(memv code '(404 405))
     (misconfigured
      (if executor
          (format "Nothing answered at executor ~a's endpoint path; it must be the full URL, ending in ~a." executor (hash-ref seam 'path))
          (format "Nothing answered at that path; ~a must be the full URL, such as http://127.0.0.1:11434~a." (hash-ref seam 'url) (hash-ref seam 'path))))]
    [(memv code '(401 403))
     (misconfigured
      (if executor
          (format "The server refused executor ~a's credential." executor)
          (format "The server refused the credential; check ~a." (hash-ref seam 'key))))]
    [else (raise-upstream who code head)]))

;; A failure that never got a status: refused, unreachable, timed out. Our own
;; message (llm.rkt's), which names the host and the reason and no content.
(define (raise-endpoint-transport who seam e #:executor [executor #f])
  (raise-upstream
   who #f
   (format "could not get an answer from the ~a endpoint (~a). ~a"
           (hash-ref seam 'what)
           ;; a socket error is several lines of Racket's own layout; one line
           ;; reads better in a toast and cannot forge a second line in a log
           (string-normalize-spaces (exn-message e))
           (if executor
               (format "Check that executor ~a's server is running." executor)
               (format "Check ~a and that the model server is running." (hash-ref seam 'url))))))

;; The failures `raise-endpoint-transport` is for. A model-retryable `malformed`
;; (a 200 that is not JSON) is a server misbehaving and belongs here too.
(define (transport-failure? e)
  (or (exn:fail:model-retryable? e) (exn:fail:network? e)))

(define (transport-error-kind e)
  (define r (and (exn:fail:model-retryable? e) (exn:fail:model-retryable-reason e)))
  (case r
    [(timeout idle) "timeout"]
    [(network) "unreachable"]
    [else "transport"]))

(define (env k) (let ([v (getenv k)]) (and v (not (string=? v "")) v)))
(define (model-url)  (tmach-env "MODEL_URL"))
(define (model-name) (or (tmach-env "MODEL") "local"))
(define (model-key)  (tmach-env "MODEL_KEY"))

;; What the ENV-CONFIGURED local model can do (LAY-9). The named backends keep
;; their capability document on the executor row; the local model has no row, and
;; it is the path most calls take — so without this the operator who most needs
;; the warning is the one who gets none. That operator is not hypothetical: the
;; failure this feature exists to catch is pointing TELEMACHUS_MODEL at a model
;; that cannot tool-call, and Japanese models of a given size lead on general
;; benchmarks while lagging specifically on function-calling.
;;
;;   TELEMACHUS_MODEL_CAPS="tools=false,json_schema=true"
;;
;; Unset, or a key left out, means UNKNOWN — and unknown is permissive, so
;; nothing that works today starts failing.
(define (model-caps)
  (define raw (tmach-env "MODEL_CAPS"))
  (cond
    [(not raw) (hasheq)]
    [else
     (for/fold ([h (hasheq)]) ([part (in-list (string-split raw ","))])
       (define kv (string-split (string-trim part) "="))
       (cond
         [(= 2 (length kv))
          (define v (string-downcase (string-trim (cadr kv))))
          (hash-set h (string->symbol (string-trim (car kv)))
                    (cond [(member v '("true" "yes" "1")) #t]
                          [(member v '("false" "no" "0")) #f]
                          [else 'unknown]))]
         [else h]))]))

(define (local-capability-refusal needs)
  (define caps (model-caps))
  (for/or ([k (in-list needs)])
    (and (eq? (hash-ref caps k 'unknown) #f)
         (format "the configured model (~a) declares it cannot do ~a — see TMACH_MODEL_CAPS"
                 (model-name) k))))

;; ---- the context window, and the two layers that keep a prompt inside it -----
;;
;; #231. THE FAILURE THIS EXISTS FOR IS A WRONG ANSWER PRESENTED AS A RIGHT ONE,
;; which is the one shape this platform refuses everywhere else it can see it.
;; Measured against the demo box's own ollama, `qwen2.5:7b`, one system prompt
;; asking for a Japanese translation and plain English prose as the user turn:
;;
;;     input chars   usage.prompt_tokens   finish_reason   the reply
;;         2,000             390               stop        Japanese, correct
;;         8,000           1,470               stop        Japanese, correct
;;        24,000           4,095               stop        ENGLISH, a summary
;;        45,000           4,095               stop        ENGLISH, "your message
;;                                                         was cut off at the end"
;;
;; `GET /api/ps` reports `context_length: 4096` while `/api/show` reports the
;; model's own `qwen2.context_length: 32768` — the SERVER serves a window eight
;; times smaller than the model's, which is ollama's default and therefore the
;; ordinary deployment. Past the window the prompt is discarded OLDEST FIRST,
;; and the oldest message is the SYSTEM PROMPT: so the instruction to translate
;; is exactly what gets dropped, the model is left holding a bare document with
;; no task, and it does the reasonable thing with it — it chats about it, in
;; English. Every row above reports `finish_reason: "stop"`, so the provider
;; calls it a clean and complete success, and the platform stored it as the
;; translation.
;;
;; AND IT CANNOT BE FIXED BY SENDING A FIELD, which was the first thing I tried
;; and is the fix a reader will reach for. `num_ctx` is an OLLAMA option, not an
;; OpenAI one, and the compatibility endpoint drops it: `{"options":{"num_ctx":
;; 16384}}` and a top-level `{"num_ctx":16384}` both came back `prompt_tokens:
;; 4095`, unchanged. The window is the SERVER's to set
;; (`OLLAMA_CONTEXT_LENGTH`, or a Modelfile `PARAMETER num_ctx`), so the only
;; honest thing a client can do is know the number and stay inside it — which is
;; why this is a declared budget and a detector rather than a header.
(define CONTEXT-DEFAULT 4096)   ; ollama's own default, so it is right unchanged for the common case
(define CONTEXT-RESERVE 256)    ; the system prompt, a glossary, and the wire's own overhead

;; An unparseable or non-positive value falls back to the default, NEVER to 0 —
;; every default-bearing knob here follows that rule, and a 0 would refuse every
;; prompt ever sent.
(define (model-context)
  (define n (string->number (string-trim (or (tmach-env "MODEL_CONTEXT") ""))))
  (if (and (exact-integer? n) (> n 0)) n CONTEXT-DEFAULT))

;; THE BUDGET IS IN CHARACTERS, and that is a deliberate choice of unit: a
;; character count is what a caller can check before it sends anything, what a
;; person can see ticking beside an input field, and what the server can refuse
;; on — one number in one place rather than a token estimate computed twice and
;; disagreeing by a browser.
;;
;; Where the number comes from: a translation's OUTPUT is about as long as its
;; input (measured above — 1,470 prompt tokens against 1,483 completion ones, a
;; ratio of 1.01), so the window has to hold the input TWICE. `estimate-tokens`
;; is four characters to the token, so
;;
;;     max chars = 4 * (context - reserve) / 2
;;
;; which is 7,680 for a 4,096 window. What says that is in the right PLACE
;; rather than merely arithmetically derived is the measurement either side of
;; it: 8,000 characters translated correctly and 24,000 did not.
;;
;; IT IS AN ENGLISH NUMBER, AND THAT IS THE LIMITATION TO READ FIRST. CHUNK-2's
;; finding applies here unchanged: Japanese runs near ONE token per character
;; where English runs near four, so 7,680 characters of Japanese is ~7,680
;; tokens and overruns a window the same count of English sits comfortably
;; inside. A per-language ratio nobody has measured would be the confident wrong
;; answer, so this layer does not guess at one — what catches that case is the
;; BACKSTOP below, which does not estimate anything and asks the provider what
;; it actually read.
(define (max-input-chars)
  (max 1000 (quotient (* 4 (- (model-context) CONTEXT-RESERVE)) 2)))

;; `usage.prompt_tokens` is the free truncation detector and this platform threw
;; it away: `response-tokens` reads `total_tokens` alone, and until now the
;; EMBEDDING path was the only reader of the prompt count anywhere in the tree.
;;
;; THE TEST IS THE PIN, NOT A RATIO AGAINST OUR OWN ESTIMATE — and A CONTROL IS
;; WHAT CORRECTED ME ABOUT WHY. My first reason was that the measured ratios
;; straddle any threshold: a healthy 8,000-character call reports 73.5% of its
;; chars/4 estimate and the truncated 24,000-character one reports 68%. That is
;; a thin margin and it is NOT the argument, because substituting
;; `prompt_tokens < 0.70 * estimate` for the pin passed every English row —
;; 0.70 sits between 68 and 73.5 and separates them perfectly.
;;
;; THE REASON A RATIO FAILS IS THE LANGUAGE, which is CHUNK-2's finding arriving
;; where it does real damage. `estimate-tokens` is four characters to the token,
;; an ENGLISH figure; Japanese runs near ONE. So 8,000 characters of Japanese is
;; ~8,000 real tokens, the estimate says 2,000, and a prompt truncated at 4,095
;; reports MORE tokens than we estimated we sent — every ratio test reads it as
;; comfortably healthy and the detector goes quiet on exactly the input the
;; pre-flight cap is also weakest on. The two layers would then have the SAME
;; blind spot, which is the one thing a backstop must not share with the thing
;; it backs up.
;;
;; AND MY FIRST VERSION OF THE PIN HAD THE SAME BLIND SPOT, which the Japanese
;; case found one commit after I wrote that paragraph. It read "it reported a
;; windowful AND our estimate of what we sent exceeds it" — and for 8,000
;; characters of Japanese the estimate is 2,000 against a reported 4,095, so the
;; second half is false and the detector went quiet on the very input it had
;; just been argued to cover. A guard phrased in estimated TOKENS cannot escape
;; the estimate.
;;
;; What it is phrased in now is CHARACTERS, because a token covers at least one
;; character in every tokenizer — so a character count is a sound upper bound on
;; the token count of what we sent, which is all the guard needs and is
;; language-independent. The test is: the provider reported a token count equal
;; to the window we believe it has, and we sent at least that many characters.
;; `test/translate-tests.rkt` carries the Japanese case, and the ratio control
;; fails it.
;;
;; WHAT IT DOES NOT CATCH, AND I CLAIMED IT DID. The first version of this
;; paragraph said that raising `TMACH_MODEL_CONTEXT` without raising the
;; server's real window leaves the pre-flight cap useless "while this catches
;; the overrun and says so by name — that is what makes the cap safe to raise".
;; That is FALSE, and running it on the live box is what said so: declared
;; 16,384 against an ollama serving 4,096, a 32,256-character input came back in
;; English with `prompt_tokens: 4095` and nothing fired, because 4,095 is far
;; BELOW the declared band.
;;
;; The band's upper bound is what makes an under-declaration safe and its lower
;; bound is what makes an over-declaration invisible, and the two cannot both be
;; had, because at realistic sizes the observation is the same: a token count
;; below the declared window, over characters that could have produced it. There
;; is no sound language-independent test that separates "a complete prompt on a
;; bigger window than we were told" from "a truncated prompt on a smaller one".
;; A pin on the power-of-two boundaries below the declared window WOULD separate
;; them — real windows are powers of two and ollama reports window minus one —
;; and it is rejected as a REFUSAL rather than overlooked: a genuinely complete
;; ~4,096-token prompt on a 32,768 server would be refused by it, which is on
;; the order of one request in a thousand, and refusing a good answer that often
;; is worse than this gap.
;;
;; So the contract is that the DECLARATION MUST BE TRUTHFUL, which is why the
;; default is the one ollama itself ships and `docs/ops/configuration.md` says
;; to raise this only together with the server's real window.
;; `test/translate-tests.rkt` pins the gap so the coverage cannot be mistaken,
;; and the stateful version — the highest `prompt_tokens` ever seen from a
;; backend being far under its declared window, which the model-request log
;; already holds the data for — is the honest way to close it and is its own
;; piece of work.

;; EVERYTHING THAT GOES INTO THE PROMPT, IN CHARACTERS — and the second argument
;; is why this is its own function rather than a `for/sum` inside the detector.
;;
;; The first version counted `messages` and nothing else, and `#:extras` is
;; where the TOOL SCHEMAS ride. So on the agent's path the detector was blind to
;; 22,599 characters of the prompt — measured, on the shipped tool set — and
;; went quiet on the one caller whose prompt is mostly not messages. That is the
;; same silent truncation #231 was filed about, in the same function, found one
;; session later from the other side: the agent's six rounds each reported
;; `prompt_tokens: 4095` against 356 characters of messages, `(<= 4095 356)` was
;; false, and nothing fired.
;;
;; A token covers at least one character in every tokenizer and every language,
;; so a character count is a SOUND upper bound on the token count of what was
;; sent — which is the only property the guard needs, and the only one an
;; estimate cannot give. The extras are counted as the JSON they are serialized
;; into, because that is literally what crosses the wire.
(define (prompt-chars messages [extras (hasheq)])
  (+ (for/sum ([m (in-list messages)])
       (let ([c (hash-ref m 'content "")])
         (if (string? c) (string-length c) 0)))
     (if (or (not (hash? extras)) (zero? (hash-count extras)))
         0
         (with-handlers ([exn:fail? (lambda (_) 0)])
           (string-length (jsexpr->string extras))))))

(define (prompt-truncated? prompt-tokens messages [extras (hasheq)])
  (define ctx (model-context))
  (define chars (prompt-chars messages extras))
  (and (number? prompt-tokens)
       ;; IT READ A NUMBER OF TOKENS EQUAL TO THE WINDOW WE THINK IT HAS. The
       ;; band is narrow in both directions on purpose. Below it, nothing is
       ;; wrong. ABOVE it the declared window is simply too small — a server
       ;; serving 32,768 while `TMACH_MODEL_CONTEXT` says 4,096 would report
       ;; 5,000 tokens for a perfectly complete prompt, and a bare `>=` would
       ;; refuse it. ollama reports the window minus one.
       (<= (- ctx 2) prompt-tokens (+ ctx 1))
       ;; …AND THE TEXT WAS LONG ENOUGH FOR THAT TO MEAN ANYTHING. Without this
       ;; a declared window far below the real one makes every short prompt look
       ;; pinned. It is the sound bound above, so it holds in any language.
       (<= prompt-tokens chars)))

(define (truncation-message who prompt-tokens)
  (format (string-append
           "the model read only ~a tokens of this prompt, which is its whole context window"
           " (~a) — the rest was DISCARDED before it was read, oldest first, which drops the"
           " instructions and leaves an answer about nothing. The reply has been refused rather"
           " than returned. Send less text (the limit is about ~a characters of English at this"
           " window), or raise the window on the model server itself (for ollama,"
           " OLLAMA_CONTEXT_LENGTH) and set TMACH_MODEL_CONTEXT to match.")
          prompt-tokens (model-context) (max-input-chars)))

;; ---- EMB-1: the embedding endpoint is its OWN, and that is forced ------------
;; An embedding model is a DIFFERENT model from the chat model — `nomic-embed-text`
;; or `bge-m3`, never `qwen2.5:7b` — so the model NAME cannot be shared with
;; `TMACH_MODEL`, and once the name is separate the URL may as well be rather
;; than derived by surgery on `/v1/chat/completions`. That derivation is the
;; obvious shortcut and it is wrong twice: it assumes the embedding model lives
;; on the same server as the chat model, and it would silently send the chat
;; model's NAME to an endpoint that cannot use it.
(define (embed-url)   (tmach-env "EMBED_URL"))
(define (embed-model) (or (tmach-env "EMBED_MODEL") "local-embed"))
(define (embed-key)   (tmach-env "EMBED_KEY"))

;; EMB-3: CONFIGURATION IS THE CAPABILITY. #163 asked for an `embeddings` entry in
;; LAY-9's capability document, on the premise that embeddings ride the chat
;; endpoint — with an endpoint of their own there is nothing for a declaration to
;; add, and a declared capability that can disagree with whether the endpoint is
;; set would be a second answer to one question (`executor-can-run?`'s drift). An
;; unset endpoint is refused BY NAME before anything leaves, which is the property
;; the capability was wanted for. The day an embedding is ROUTED to a named
;; executor, that executor's document is where `embeddings` belongs.
(define (embed-configured?) (and (embed-url) #t))

;; ---- transcription (#192, VOICE-1…4) ------------------------------------------
;;
;; VOICE-1 — ITS OWN ENDPOINT AND ITS OWN MODEL NAME, which is EMB-1's argument
;; arriving a third time and is no weaker for the repetition: a transcription
;; model is `whisper-large-v3` or `parakeet`, never `qwen2.5:7b` and never
;; `nomic-embed-text`, so the name cannot be shared with either — and once the
;; name is separate the URL may as well be. Deriving
;; `/v1/audio/transcriptions` from `TMACH_MODEL_URL` assumes one server and
;; would send the chat model's name to an endpoint that cannot use it.
(define (transcribe-url)   (tmach-env "TRANSCRIBE_URL"))
(define (transcribe-model) (or (tmach-env "TRANSCRIBE_MODEL") "whisper-1"))
(define (transcribe-key)   (tmach-env "TRANSCRIBE_KEY"))
(define (transcribe-configured?) (and (transcribe-url) #t))

;; ---- text to speech (VAG-5) ---------------------------------------------------
;;
;; The fourth seam and the third to get its own endpoint and model name, for
;; VOICE-1's reason: a speech model is Kokoro or Piper, never a chat model. The
;; VOICE is the seam's too, because which voices exist is the server's fact and a
;; caller naming one the server lacks should be told by that server.
(define (speech-url)   (tmach-env "SPEECH_URL"))
(define (speech-model) (or (tmach-env "SPEECH_MODEL") "tts-1"))
(define (speech-voice) (tmach-env "SPEECH_VOICE"))
(define (speech-key)   (tmach-env "SPEECH_KEY"))
(define (speech-configured?) (and (speech-url) #t))

(define (model-configured?) (and (model-url) #t))
(define (model-info)
  (hasheq 'configured (model-configured?)
          'url (or (model-url) 'null)
          'model (model-name)
          ;; #231's two numbers, so a prompt field can count against the SERVER's
          ;; limit rather than a literal of its own — `GET /api/translate` already
          ;; reports `max_chars` for the same reason, and two console copies of
          ;; one budget is LIVE-IN's shape.
          'context (model-context)
          'max_chars (max-input-chars)
          'capabilities (model-caps)))

;; total_tokens as the provider reported it, or #f. The agent needs the count
;; WITHOUT the text: a tool-call-only turn has no readable content, which is
;; exactly the case parse-chat-response refuses.
(define (response-tokens resp)
  (define t (hash-ref (hash-ref resp 'usage (hasheq)) 'total_tokens #f))
  (and (number? t) t))

(define (estimate-tokens . strs)
  (max 1 (quotient (for/sum ([s (in-list strs)]) (string-length s)) 4)))

;; PURE: pull reply text + total_tokens (or #f) out of an OpenAI-compatible resp.
;; Content PARTS are read, not discarded (issue #18): a provider that answers
;; `[{type:"text",…}]` used to produce "" here, and an empty reply the caller
;; could not tell from a quiet model. A content that carries parts and no text is
;; refused by name instead.
;; ONE PARSER. The reply is `chat-result`'s, so the two cannot read a response two ways: `chat-result`
;; carries the finish reason and this does not, which is the whole difference between them.
(define (parse-chat-response resp)
  (values (hash-ref (chat-result resp 'run-chat) 'reply) (response-tokens resp)))

;; PURE: the result hash a pull worker posts back for an `infer.chat` job — the reply text, the
;; token count, and the provider's own reason for stopping.
;;
;; `finish_reason` IS CARRIED BECAUSE A CUT REPLY LOOKS COMPLETE. A reply the model's output ceiling
;; stopped can still close its JSON object and still be missing the rest of the document, so no
;; consumer of the stored result can tell by reading the text, and the platform's own detector
;; measures the PROMPT it sent rather than the reply it received (see #231's note above). A document
;; extraction that stops at the ceiling therefore reaches a customer as a complete read unless the
;; provider's own word travels with the reply — which is what this key is for (found 2026-12-09).
;;
;; `stop_reason` is read second because some providers spell it that way; `#f` when the provider says
;; nothing, which is the honest answer rather than a guess at "stop". `who` is the error's own name,
;; so a worker's refusal reads as the worker's rather than as `run-chat`'s.
(define (chat-result resp [who 'run-chat])
  (define choices (hash-ref resp 'choices '()))
  (define choice (and (pair? choices) (car choices)))
  (define-values (reply problem)
    (if choice
        (content->text (hash-ref (hash-ref choice 'message (hasheq)) 'content ""))
        (values "" #f)))
  (when problem (error who "the model's reply could not be read as text: ~a" problem))
  (define reason
    (and choice
         (let ([r (hash-ref choice 'finish_reason #f)])
           (cond [(string? r) r]
                 [else (let ([spelled (hash-ref choice 'stop_reason #f)])
                         (and (string? spelled) spelled))]))))
  ;; THE KEY IS ABSENT WHEN THE PROVIDER SAID NOTHING, rather than present and false: the contract is one
  ;; shape, `finish_reason` is a string when the provider gave it, and a reader asks for it with a default.
  ;; `#f` written to the wire is `false`, which reads like a value.
  (define base (hasheq 'reply reply
                       'tokens_used (or (response-tokens resp) (estimate-tokens reply))))
  (if reason (hash-set base 'finish_reason reason) base))

(define (headers* key)
  (append (list "Content-Type: application/json")
          (if key (list (string-append "Authorization: Bearer " key)) '())))

;; Would this call be answered by the SIMULATED echo rather than by a model?
;; (issue #64) The echo exists so the platform is demoable with nothing running,
;; and that is worth keeping — but a caller got a plausible-looking reply with
;; nothing saying no model was ever called, which is the gotcha that keeps being
;; rediscovered as "the judge is broken".
;;
;; This is the SAME decision `run-chat` makes, read from the same `backend` seam,
;; because one policy now has two askers: the call, which must decide, and the
;; endpoint, which must explain. Two implementations would drift — the shape
;; QUOTA-3 settled for a held job's reason. It is PURE and cheap, so an endpoint
;; may ask it on every request.
;;
;; A NAMED executor is never simulated: a pull worker answers it, or `run-chat`
;; refuses it by name. Only the unnamed local path can fall through to the echo.
(define (chat-simulated? [executor #f])
  (define-values (_u _m _k conf?) (backend executor))
  (and (not conf?) (not executor)))

;; resolve a backend: a named federated executor, else the env-configured local.
;; -> (values url model key configured?)
(define (backend name)
  (cond
    [(and name (executor-config name)) => (lambda (c) (values (car c) (cadr c) (caddr c) #t))]
    [else (values (model-url) (model-name) (model-key) (model-configured?))]))

;; model-exchange : the ONE place a model request leaves this process.
;;
;; Routing (a named push backend, else the env-configured local node), the
;; deadline, the bounded retry and the status check all live here, so a feature
;; that adds one of them cannot reach some callers and miss others. That is not
;; hypothetical: the agent built its own HTTP call, so slice 66's pull executors
;; and slice 67's model roles never applied to it, and it metered an ESTIMATE
;; because it threw the provider's `usage` away.
;;
;; Response PARSING is deliberately NOT here. The agent's tool-call parser takes
;; any registered tool name; the chat parser goes through function-call->tool-block,
;; which drops anything outside `tool-tags`. Folding them together would silently
;; disable every plugin tool.
;;
;; A named executor that is not a push backend is REFUSED rather than quietly
;; served by the local model: a misroute that reports the executor's name back to
;; the caller is the worst shape this can take.
;;
;; -> (values jsexpr url model)
(define (model-exchange messages #:extras [extras (hasheq)] #:temperature [temp 0.7]
                        #:executor [executor #f] #:who [who 'model]
                        ;; LAY-9: what this call REQUIRES of the backend —
                        ;; '(tools), '(json_schema). A backend that declares it
                        ;; cannot do one is refused BY NAME here, instead of the
                        ;; provider answering an opaque 400 three layers down.
                        ;; An undeclared capability is unknown, and unknown is
                        ;; allowed: nothing that works today starts failing.
                        #:needs [needs '()])
  (when (and executor (not (executor-config executor)))
    (error who "executor ~a is not a push backend, so this call cannot be routed to it" executor))
  ;; the named backend's document, or the local model's environment — the local
  ;; path is checked too, because it is the one most calls take
  (let ([bad (if executor (capability-refusal executor needs) (local-capability-refusal needs))])
    (when bad
      (log-model-request! #:executor executor #:transport "push" #:messages messages
                          #:status "refused" #:error-kind "capability")
      (error who "~a" bad)))
  (define-values (url mdl key conf?) (backend executor))
  ;; RED-20 and RED-26: a hosted backend with no no_content_logging declaration
  ;; when the instance requires one, and a document whose sensitivity label this
  ;; executor is not allowed to see unredacted. Refused HERE, before the body is
  ;; composed, because the point of either check is that the content does not
  ;; leave — a refusal after
  ;; the POST would be a report, not a policy. The refusal is itself a row: a
  ;; call that was stopped is exactly what somebody auditing this would look for.
  (let ([bad (and conf? (egress-refusal executor url))])
    (when bad
      (log-model-request! #:executor executor #:transport "push" #:model mdl #:endpoint url
                          #:messages messages #:status "refused" #:error-kind "policy")
      (raise-user-error who "~a" bad)))
  ;; #123: raise-user-error, not `error`. This is a deliberate, documented
  ;; refusal a CALLER has to see — and until the 500 stopped carrying
  ;; exn-message, the only reason it reached them was that leak. It is the
  ;; caller's mistake (or their operator's), so it is a 400.
  (unless conf? (raise-user-error who "no model configured (set TMACH_MODEL_URL)"))
  (define body
    (for/fold ([b (hasheq 'model mdl 'messages (sanitize-wire-messages messages)
                          'temperature temp 'stream #f)])
              ([(k v) (in-hash extras)])
      (hash-set b k v)))
  (define started (current-inexact-milliseconds))
  (define (log! status #:kind [kind #f] #:http [http #f] #:tokens [tokens #f])
    (log-model-request! #:executor executor #:transport "push" #:model mdl #:endpoint url
                        #:messages messages #:tokens tokens #:status status
                        #:error-kind kind #:http-status http #:ms (ms-since started)))
  ;; RED-19: the row is what the request WAS, so a transport failure is logged
  ;; too. A 502 from somebody else's gateway is precisely the row an operator
  ;; auditing a hosted backend came to read, and a log that only recorded
  ;; successes would agree with every happy path.
  (define-values (code resp)
    (with-handlers ([exn:fail? (lambda (e)
                                 (log! "error" #:kind (transport-error-kind e))
                                 (if (transport-failure? e)
                                     (raise-endpoint-transport who (seam-for "model") e #:executor executor)
                                     (raise e)))])
      (http-post-json url body (headers* key))))
  (unless (= code 200)
    (log! "error" #:kind "http" #:http code)
    (raise-endpoint-http who (seam-for "model") code (provider-detail resp) mdl #:executor executor))
  ;; #231 — THE BACKSTOP, and it is here for RED-16's reason: this is the one
  ;; place a push request leaves, so every caller gets it rather than whichever
  ;; one remembered. A silently truncated prompt is a wrong answer for an
  ;; extraction, a classification and a knowledge-graph pass exactly as much as
  ;; for a translation; it was only ever REPORTED for the translation because
  ;; that is the one whose output a person reads in full.
  ;;
  ;; It is a `raise-user-error`, so a 400 rather than a 500 (#123): the caller
  ;; or their operator sent more than the window holds, and the message names
  ;; both numbers and both remedies. Refusing is the point — the alternative is
  ;; the thing #231 was filed about, an answer about a document with its
  ;; instructions missing, stored as though it were the answer.
  ;;
  ;; It is logged as a request that FAILED, with its own error kind, because an
  ;; operator looking at `GET /api/model-requests` to find out why answers went
  ;; strange should find the reason there rather than an unbroken run of `ok`.
  (let ([pt (hash-ref (hash-ref resp 'usage (hasheq)) 'prompt_tokens #f)])
    (when (prompt-truncated? pt messages extras)
      (log! "error" #:kind "truncated" #:http 200 #:tokens (response-tokens resp))
      (raise-user-error who "~a" (truncation-message who pt))))
  (log! "ok" #:http 200 #:tokens (response-tokens resp))
  (values resp url mdl))

;; embed-exchange : the ONE place an EMBEDDING request leaves this process.
;;
;; EMB-2: THE POLICY IS SHARED AND THE BODY IS NOT. Everything between the
;; caller and the socket — the egress refusal, the no-content-logging policy, the
;; request log, the transport error classification — is the same question for an
;; embedding as for a chat, and RED-16 is the lesson that made this a seam rather
;; than a call site: `model-exchange`'s own header called itself "the ONE place a
;; model request leaves this process" while `run-chat-stream` and the pull wire
;; each had their own, and a log covering one of three was silent about exactly
;; the paths an operator would check. An embedding sends DOCUMENT TEXT to a
;; backend; it must not be the fourth.
;;
;; What is NOT shared is the body, the response shape and what a token means. A
;; chat reports `total_tokens` over a prompt and a completion; an embedding has
;; an input count and no output at all, which is the shape JUDGE-10 met with
;; `output_tokens` always 0 and answered with a dimension of its own.
;;
;; EMB-4: A NAMED EXECUTOR IS REFUSED BY NAME. An executor's document declares
;; ONE endpoint and it is its chat endpoint, so serving the call from the
;; instance's embedding endpoint while the caller believes it went to the
;; executor is the misroute-that-lies this module refuses everywhere else. Model
;; ROLES point at executors, so this is reachable the moment somebody sets the
;; utility role — it is a refusal, not an impossibility.
;;
;; -> (values (listof (vectorof real)) input-tokens url model)
(define (embed-exchange texts #:executor [executor #f] #:who [who 'embed])
  (when executor
    (log-model-request! #:executor executor #:transport "push" #:operation "embed"
                        #:messages (for/list ([t (in-list texts)])
                                     (hasheq 'role "user" 'content t))
                        #:status "refused" #:error-kind "capability")
    (raise-user-error who
      (string-append "an embedding cannot be routed to the named executor '~a': an executor "
                     "declares one endpoint and it is its chat endpoint. Embeddings use the "
                     "instance's TMACH_EMBED_URL.") executor))
  (define url (embed-url))
  (define mdl (embed-model))
  (define msgs (for/list ([t (in-list texts)]) (hasheq 'role "user" 'content t)))
  ;; the same order model-exchange uses: refuse before composing, because the
  ;; point of either check is that the content does not leave.
  (let ([bad (and (embed-configured?) (egress-refusal #f url))])
    (when bad
      (log-model-request! #:executor #f #:transport "push" #:operation "embed" #:model mdl
                          #:endpoint url #:messages msgs #:status "refused" #:error-kind "policy")
      (raise-user-error who "~a" bad)))
  (unless (embed-configured?)
    (raise-user-error who "no embedding model configured (set TMACH_EMBED_URL)"))
  (when (null? texts) (error who "nothing to embed"))
  (define body (hasheq 'model mdl 'input texts))
  (define started (current-inexact-milliseconds))
  (define (log! status #:kind [kind #f] #:http [http #f] #:tokens [tokens #f])
    (log-model-request! #:executor #f #:transport "push" #:operation "embed" #:model mdl
                        #:endpoint url #:messages msgs #:tokens tokens #:status status
                        #:error-kind kind #:http-status http #:ms (ms-since started)))
  (define-values (code resp)
    (with-handlers ([exn:fail? (lambda (e)
                                 (log! "error" #:kind (transport-error-kind e))
                                 (if (transport-failure? e)
                                     (raise-endpoint-transport who (seam-for "embedding") e)
                                     (raise e)))])
      (http-post-json url body (headers* (embed-key)))))
  (unless (= code 200)
    (log! "error" #:kind "http" #:http code)
    (raise-endpoint-http who (seam-for "embedding") code (provider-detail resp) mdl))
  (define vecs (embedding-vectors resp (length texts) who))
  (define toks (embedding-tokens resp))
  (log! "ok" #:http 200 #:tokens toks)
  (values vecs toks url mdl))


;; ---- the transcription wire --------------------------------------------------
;;
;; VOICE-2 — THE BODY IS `multipart/form-data`, WHICH IS THE ONE THING THIS SEAM
;; DOES NOT SHARE WITH THE OTHER TWO. `/v1/audio/transcriptions` takes a FILE
;; part; there is no JSON spelling of it in the OpenAI shape, and inventing one
;; would mean picking a provider that accepts base64 and excluding the rest.
;; `http-post-data` is `http-post-json` with the encoding lifted out, so this
;; posts through exactly the connection discipline the other two do — the
;; descriptor leak `llm.rkt`'s header was written about would otherwise be
;; reintroduced for the request kind carrying the LARGEST body.
;;
;; THE BOUNDARY IS CHECKED AGAINST THE PAYLOAD, not merely randomised. Audio is
;; arbitrary bytes, so a boundary that happens to occur inside them truncates the
;; part — and what that produces is not an error but a SHORTER transcript, which
;; nothing downstream can detect. One in 2^128 is not the argument; the argument
;; is that checking costs one scan of bytes already in memory.
;;
;; AND NO TEST CAN FALSIFY IT, which `voice-tests.rkt` case 12 says where somebody
;; might otherwise trust it to catch a regression: the boundary is 64 random bits,
;; so a fixture cannot contain one, and neutralising this check changes no
;; assertion. VEC-13's unpinnable pin — the reason to write the check down rather
;; than a reason it is redundant. Falsifying it would need the generator seeded,
;; which is a seam worth more than the property is.
(define BOUNDARY-TRIES 8)

(define (fresh-boundary payload)
  (let loop ([n BOUNDARY-TRIES])
    (define b (format "----TelemachusBoundary~a~a"
                      (number->string (random 4294967087) 16)
                      (number->string (random 4294967087) 16)))
    (cond
      [(not (regexp-match? (regexp (regexp-quote b)) payload)) b]
      [(> n 0) (loop (sub1 n))]
      ;; Eight independent 64-bit boundaries all occurring in one payload is not
      ;; chance; it is somebody constructing the input. Refused rather than sent.
      [else (error 'transcribe-exchange
                   "could not compose a multipart boundary absent from the audio")])))

;; `fields` is an ordered list of (name . value) string pairs; `file` is
;; (name filename content-type bytes). Ordered deliberately: a provider that
;; streams the parse wants `model` before the file, because it can then reject an
;; unknown model without reading a 40 MB body.
(define (multipart-body fields file)
  (define payload (list-ref file 3))
  (define b (fresh-boundary payload))
  (define out (open-output-bytes))
  (define (crlf) (write-bytes #"\r\n" out))
  (for ([f (in-list fields)])
    (write-string (format "--~a" b) out) (crlf)
    (write-string (format "Content-Disposition: form-data; name=\"~a\"" (car f)) out) (crlf)
    (crlf)
    (write-string (cdr f) out) (crlf))
  (write-string (format "--~a" b) out) (crlf)
  (write-string (format "Content-Disposition: form-data; name=\"~a\"; filename=\"~a\""
                        (car file) (cadr file)) out) (crlf)
  (write-string (format "Content-Type: ~a" (caddr file)) out) (crlf)
  (crlf)
  (write-bytes payload out) (crlf)
  (write-string (format "--~a--" b) out) (crlf)
  (values (get-output-bytes out)
          (format "multipart/form-data; boundary=~a" b)))

;; audio bytes -> (values text duration-or-#f language-or-#f url model)
;;
;; VOICE-3 — WHAT IS LOGGED IS THAT A TRANSCRIPTION HAPPENED, AND NOT THE AUDIO.
;; `log-model-request!` takes `messages` and digests them (RED-18); audio is not
;; a message and a digest of 40 MB of it would be an HMAC nobody can ever
;; reproduce or compare. So the logged "message" is the FILENAME and the byte
;; count — enough for an operator auditing egress to see what left and how much
;; of it, and nothing that could reconstruct a word of the recording. The
;; transcript is never logged either: it is the content, and the row is the
;; record that a request was made.
(define (transcribe-exchange payload
                             #:filename [filename "audio"]
                             #:content-type [ct "application/octet-stream"]
                             #:language [language #f]
                             #:prompt [prompt #f]
                             #:who [who 'transcribe-exchange])
  (define url (transcribe-url))
  (define mdl (transcribe-model))
  (define msgs (list (hasheq 'role "user"
                             'content (format "~a (~a bytes)" filename (bytes-length payload)))))
  ;; refuse before composing, which is the point of either check: the content
  ;; must not leave. The order is `model-exchange`'s and `embed-exchange`'s.
  (let ([bad (and (transcribe-configured?) (egress-refusal #f url))])
    (when bad
      (log-model-request! #:executor #f #:transport "push" #:operation "transcribe" #:model mdl
                          #:endpoint url #:messages msgs #:status "refused" #:error-kind "policy")
      (raise-user-error who "~a" bad)))
  (unless (transcribe-configured?)
    (raise-user-error who "no transcription model configured (set TMACH_TRANSCRIBE_URL)"))
  (when (zero? (bytes-length payload)) (error who "nothing to transcribe"))
  (define-values (body body-ct)
    (multipart-body (append (list (cons "model" mdl)
                                  ;; `verbose_json` is asked for because it
                                  ;; carries the DURATION and the detected
                                  ;; language; a server that only speaks `json`
                                  ;; answers `{"text": …}` and the reader takes
                                  ;; that, so asking costs nothing.
                                  (cons "response_format" "verbose_json"))
                            (if language (list (cons "language" language)) '())
                            (if prompt (list (cons "prompt" prompt)) '()))
                    (list "file" filename ct payload)))
  (define started (current-inexact-milliseconds))
  (define (log! status #:kind [kind #f] #:http [http #f])
    (log-model-request! #:executor #f #:transport "push" #:operation "transcribe" #:model mdl
                        #:endpoint url #:messages msgs #:status status
                        #:error-kind kind #:http-status http #:ms (ms-since started)))
  (define hs (append (list (string-append "Content-Type: " body-ct))
                     (let ([k (transcribe-key)])
                       (if k (list (string-append "Authorization: Bearer " k)) '()))))
  (define-values (code resp)
    (with-handlers ([exn:fail? (lambda (e)
                                 (log! "error" #:kind (transport-error-kind e))
                                 (if (transport-failure? e)
                                     (raise-endpoint-transport who (seam-for "transcription") e)
                                     (raise e)))])
      (http-post-data url body hs)))
  (unless (= code 200)
    (log! "error" #:kind "http" #:http code)
    (raise-endpoint-http who (seam-for "transcription") code (provider-detail resp) mdl))
  (define text (transcription-text resp who))
  (log! "ok" #:http 200)
  (values text
          (let ([d (hash-ref resp 'duration #f)]) (and (real? d) (exact->inexact d)))
          (let ([l (hash-ref resp 'language #f)]) (and (string? l) l))
          url mdl))

;; speak-exchange : the ONE place a SPEECH request leaves this process (VAG-5).
;;
;; The egress check, the request log and the transport error classification are
;; `transcribe-exchange`'s, in the same order. What is logged is the TEXT that was
;; spoken, as a message, so it is digested like a chat prompt (RED-18) and never
;; stored; the audio that came back is not logged at all.
;;
;; WAV is asked for rather than raw PCM, because the header is the only place the
;; SAMPLE RATE is stated: Kokoro speaks at 24 kHz and a Piper voice at its own
;; rate, and a caller handed bare samples would have to guess which. A 200 that is
;; not a RIFF file is refused by name: it is a proxy or a different API, and
;; playing it would be noise.
;;
;; -> (values wav-bytes url model voice)
(define (speak-exchange text #:voice [voice #f] #:who [who 'speak-exchange])
  (define url (speech-url))
  (define mdl (speech-model))
  (define vc (or voice (speech-voice)))
  (define msgs (list (hasheq 'role "user" 'content text)))
  (let ([bad (and (speech-configured?) (egress-refusal #f url))])
    (when bad
      (log-model-request! #:executor #f #:transport "push" #:operation "speak" #:model mdl
                          #:endpoint url #:messages msgs #:status "refused" #:error-kind "policy")
      (raise-user-error who "~a" bad)))
  (unless (speech-configured?)
    (raise-user-error who "no speech model configured (set TMACH_SPEECH_URL)"))
  (when (string=? (string-trim text) "") (raise-user-error who "nothing to speak"))
  (define body (for/fold ([h (hasheq 'model mdl 'input text 'response_format "wav")])
                         ([kv (in-list (list (cons 'voice vc)))] #:when (cdr kv))
                 (hash-set h (car kv) (cdr kv))))
  (define started (current-inexact-milliseconds))
  (define (log! status #:kind [kind #f] #:http [http #f])
    (log-model-request! #:executor #f #:transport "push" #:operation "speak" #:model mdl
                        #:endpoint url #:messages msgs #:status status
                        #:error-kind kind #:http-status http #:ms (ms-since started)))
  (define hs (append (list "Content-Type: application/json")
                     (let ([k (speech-key)])
                       (if k (list (string-append "Authorization: Bearer " k)) '()))))
  (define-values (code resp)
    (with-handlers ([exn:fail? (lambda (e)
                                 (log! "error" #:kind (transport-error-kind e))
                                 (if (transport-failure? e)
                                     (raise-endpoint-transport who (seam-for "speech") e)
                                     (raise e)))])
      (http-post-data url (jsexpr->bytes body) hs #:raw? #t)))
  (unless (= code 200)
    (log! "error" #:kind "http" #:http code)
    (raise-endpoint-http who (seam-for "speech") code (provider-detail resp) mdl))
  (unless (and (bytes? resp) (>= (bytes-length resp) 44)
               (equal? (subbytes resp 0 4) #"RIFF") (equal? (subbytes resp 8 12) #"WAVE"))
    (log! "error" #:kind "http" #:http 200)
    (error who "the speech endpoint answered 200 with something that is not a WAV file"))
  (log! "ok" #:http 200)
  (values resp url mdl (or vc 'null)))

;; VOICE-4 — AN EMPTY TRANSCRIPT IS AN ANSWER, A MISSING `text` IS NOT. Silence
;; really does transcribe to "" and a recording of a quiet room is a legitimate
;; voice note, so "" is returned and the caller records a read-with-nothing. A
;; response with no `text` KEY at all is a different thing — a proxy, a gateway,
;; or a server answering some other shape — and is a named error, because
;; treating it as silence would store an empty transcript for a recording that
;; was never read. `content->text`'s rule: an empty answer must never be
;; manufactured.
(define (transcription-text resp [who 'transcribe-exchange])
  (define t (hash-ref resp 'text #f))
  (unless (string? t)
    (error who (string-append "the transcription endpoint returned no `text` — a response with "
                              "no transcript at all is a proxy or a different API, not silence")))
  t)

;; The OpenAI embeddings response: {"data":[{"index":n,"embedding":[...]},...]}.
;;
;; THE INDEX IS HONOURED RATHER THAN THE ORDER. The field exists precisely
;; because a server may answer out of order, and a nearest-label backend that
;; paired the wrong vector with the wrong label would not fail — it would
;; classify confidently and wrongly, for ever, with every figure in the
;; evaluation harness agreeing that the model is simply poor.
(define (embedding-vectors resp n who)
  (define data (hash-ref resp 'data #f))
  (unless (and (list? data) (= (length data) n))
    (error who "the embedding endpoint returned ~a vector(s) for ~a input(s)"
           (if (list? data) (length data) "no") n))
  (define slots (make-vector n #f))
  (for ([(d i) (in-indexed (in-list data))])
    (define idx (let ([v (hash-ref d 'index i)]) (if (exact-nonnegative-integer? v) v i)))
    (unless (< idx n) (error who "the embedding endpoint returned index ~a for ~a input(s)" idx n))
    (define e (hash-ref d 'embedding #f))
    (unless (and (list? e) (pair? e) (andmap real? e))
      (error who "the embedding endpoint returned no usable vector for input ~a" idx))
    (when (vector-ref slots idx)
      (error who "the embedding endpoint returned index ~a twice" idx))
    (vector-set! slots idx (for/vector ([x (in-list e)]) (exact->inexact x))))
  (define out (vector->list slots))
  (when (memf not out) (error who "the embedding endpoint left an input unanswered"))
  ;; Every vector must have the SAME width, or cosine is meaningless and would
  ;; raise deep inside the arithmetic rather than here, where the endpoint can be
  ;; named.
  (define d0 (vector-length (car out)))
  (unless (andmap (lambda (v) (= (vector-length v) d0)) out)
    (error who "the embedding endpoint returned vectors of differing widths"))
  out)

;; An embedding has an INPUT count and no output. Providers spell it
;; `prompt_tokens`; `total_tokens` is the same number here and is accepted as a
;; fallback. #f when the provider said nothing, which the meter reads as "charge
;; nothing" rather than guessing — an estimate is what the agent used to bill
;; before the model-access consolidation, and it was wrong by two orders.
(define (embedding-tokens resp)
  (define u (hash-ref resp 'usage (hasheq)))
  (define v (or (hash-ref u 'prompt_tokens #f) (hash-ref u 'total_tokens #f)))
  (and (exact-nonnegative-integer? v) v))

;; run-chat : content -> (values reply-text tokens-used).  #:executor routes to a
;; named federated backend; #f uses the local node.
;;
;; `prompt` is a string or a list of content parts (issue #18); a malformed one is
;; refused here rather than becoming an opaque provider 400. #:response-format
;; rides to the provider AND is checked against the reply — a local server that
;; ignores the field must not be able to answer a schema request with prose.
;; `#:finish-reason` is an OUT box. Not a third value, because `run-chat` has eight call sites and
;; one of them passes a chat FUNCTION (`domain/repo/doc-tools.rkt:1316`), so a third value would change
;; every such lambda's contract as well as every destructuring site. A box changes none of them: a caller
;; that passes one learns why the provider stopped, which is the only way to tell a reply cut at the
;; model's ceiling from a complete one, and a caller that passes none is unchanged.
(define (run-chat prompt #:system [system #f] #:temperature [temp 0.7] #:executor [executor #f]
                  #:response-format [rf #f] #:finish-reason [finish-reason #f])
  (define-values (_u _m _k conf?) (backend executor))
  (let ([bad (content-problem prompt)]) (when bad (error 'run-chat "~a" bad)))
  (when rf (let ([bad (response-format-problem rf)]) (when bad (error 'run-chat "~a" bad))))
  (define prompt-text (let-values ([(t _p) (content->text prompt)]) t))
  (define msgs
    (append (if system (list (hasheq 'role "system" 'content system)) '())
            (list (hasheq 'role "user" 'content prompt))))
  ;; A PULL executor's content leaves this process too — by the job row, to a
  ;; worker on another host — so it is logged with the same seam and the row says
  ;; `pull` (RED-16). A log that covered only `model-exchange` would be silent
  ;; about the two paths an operator would most want to check.
  ;;
  ;; `endpoint` is deliberately absent: the platform does not know, and must not
  ;; guess, which model URL a worker will call. So the worker's host is NOT
  ;; loopback as far as this row is concerned, which is the honest answer.
  (define pull-started (current-inexact-milliseconds))
  (define routed
    (and executor (not (executor-config executor))
         (let ([bad (egress-refusal executor #f)])
           (when bad
             (log-model-request! #:executor executor #:transport "pull" #:messages msgs
                                 #:status "refused" #:error-kind "policy")
             (raise-user-error 'run-chat "~a" bad))
           (with-handlers ([exn:fail?
                            (lambda (e)
                              (log-model-request! #:executor executor #:transport "pull"
                                                  #:messages msgs #:status "error"
                                                  #:error-kind (transport-error-kind e)
                                                  #:ms (ms-since pull-started))
                              (raise e))])
             (define r ((unbox pull-router) executor msgs temp rf))
             (when r
               ;; the router answers (reply tokens job-id): the job id is what
               ;; makes this row and the worker's settle row one call rather
               ;; than two, so the log can be counted and joined.
               (log-model-request! #:executor executor #:transport "pull" #:messages msgs
                                   #:tokens (cadr r) #:status "ok" #:job-id (caddr r)
                                   #:ms (ms-since pull-started)))
             r))))
  (define (verify! reply)
    (when rf
      (define-values (_parsed problem) (response-format-verify rf reply))
      ;; #123: the CALLER's own request — they supplied the prompt and the schema,
      ;; and the value named here is from the model's reply to it, so the detail
      ;; is theirs and this is a 400. Worth distinguishing from the copy #83
      ;; sealed: a workflow STEP's stored `error` quotes content out of a document
      ;; somebody else may own, and that one is not the requester's to read.
      (when problem
        (raise-user-error 'run-chat "the reply does not honour response_format: ~a" problem))))
  (cond
    [routed                                                    ; a pull executor answered
     (verify! (car routed))
     ;; the router may append the provider's reason as a fourth element, and a router that does not
     ;; (a test's stub, an older one) answers three. The arity of the router itself does not change.
     (when (and finish-reason (>= (length routed) 4)) (set-box! finish-reason (list-ref routed 3)))
     (values (car routed) (cadr routed))]
    ;; A NAMED executor that neither a pull worker nor the push registry owns must
    ;; not fall through: with a local model it would quietly run there while the
    ;; response still reported the executor's name, and with no local model it
    ;; would hand back the simulated upper-cased echo as if a model had answered.
    [(and executor (not (executor-config executor)))
     (error 'run-chat "executor ~a is not available: no pull worker answered and it is not a push backend" executor)]
    [(not conf?)
     ;; the simulated fallback cannot honour a schema, and pretending it did would
     ;; hand the caller an upper-cased echo as "conforming JSON"
     (when rf (raise-user-error 'run-chat "no model configured: response_format cannot be honoured"))
     (values (string-upcase prompt-text) (estimate-tokens prompt-text))]
    [else
     (define-values (resp _url _mdl)
       (model-exchange msgs #:temperature temp #:executor executor #:who 'run-chat
                       #:needs (if rf '(json_schema) '())
                       #:extras (if rf (hasheq 'response_format rf) (hasheq))))
     (define shape (chat-result resp 'run-chat))
     (define reply (hash-ref shape 'reply))
     (verify! reply)
     (when finish-reason (set-box! finish-reason (hash-ref shape 'finish_reason #f)))
     (values reply (or (response-tokens resp) (estimate-tokens prompt-text reply)))]))

;; run-chat-stream : content × (string -> void) -> (values tokens-used full-text)
;; calls `on-token` with each chunk as it arrives. The full text comes back too
;; (issue #18): a response format can only be checked once the stream has ended,
;; and the endpoint reports the verdict in its final event rather than raising
;; after it has already streamed the answer.
(define (run-chat-stream prompt on-token #:system [system #f] #:temperature [temp 0.7] #:executor [executor #f]
                         #:response-format [rf #f] #:finish-reason [finish-reason #f])
  ;; #173: a fleet request CANNOT stream, and it says so rather than quietly
  ;; streaming from somewhere else. `backend` answers the local model for any
  ;; name it does not own, so without this guard a caller who asked for the
  ;; fleet would be served by this box while the response named `@fleet` — the
  ;; "misroute that lies about where it ran" this module already refuses for a
  ;; named executor that is not a push backend. A pull worker returns a whole
  ;; reply on a job row; there is no token stream to forward.
  (when (equal? executor "@fleet")
    (raise-user-error 'run-chat
                      (string-append "the fleet cannot stream: a worker answers with a whole reply, "
                                     "not a token stream — use POST /api/ai/chat")))
  (define-values (url mdl key conf?) (backend executor))
  (let ([bad (content-problem prompt)]) (when bad (error 'run-chat "~a" bad)))
  (when rf (let ([bad (response-format-problem rf)]) (when bad (error 'run-chat "~a" bad))))
  (define prompt-text (let-values ([(t _p) (content->text prompt)]) t))
  (cond
    [(not conf?)
     (when rf (raise-user-error 'run-chat "no model configured: response_format cannot be honoured"))
     (define reply (string-upcase prompt-text))                ; simulated: stream word by word
     (when finish-reason (set-box! finish-reason "stop"))
     (for ([w (in-list (string-split reply))]) (on-token (string-append w " ")) (sleep 0.06))
     (values (estimate-tokens prompt-text) reply)]
    [else
     (define acc (open-output-string))
     (define (tap s) (write-string s acc) (on-token s))
     (define msgs
       (append (if system (list (hasheq 'role "system" 'content system)) '())
               (list (hasheq 'role "user" 'content prompt))))
     ;; RED-16: a stream does not go through `model-exchange` — it calls
     ;; `openai-llm-stream` directly — and it is still content crossing the
     ;; network. It is logged with transport `stream`, and the policy gate
     ;; applies before the first byte for the same reason it does there.
     (let ([bad (egress-refusal executor url)])
       (when bad
         (log-model-request! #:executor executor #:transport "stream" #:model mdl
                             #:endpoint url #:messages msgs #:status "refused"
                             #:error-kind "policy")
         (raise-user-error 'run-chat "~a" bad)))
     (define started (current-inexact-milliseconds))
     (define-values (_streamed streamed-reason)
       (with-handlers ([exn:fail?
                        (lambda (e)
                          (log-model-request! #:executor executor #:transport "stream" #:model mdl
                                              #:endpoint url #:messages msgs #:status "error"
                                              #:error-kind (transport-error-kind e)
                                              #:ms (ms-since started))
                          (cond
                            [(and (exn:fail:upstream? e) (exn:fail:upstream-status e))
                             (raise-endpoint-http 'run-chat (seam-for "model")
                                                  (exn:fail:upstream-status e)
                                                  (provider-detail (hasheq 'error (exn-message e)))
                                                  mdl #:executor executor)]
                            [(transport-failure? e)
                             (raise-endpoint-transport 'run-chat (seam-for "model") e #:executor executor)]
                            [else (raise e)]))])
         ((openai-llm-stream #:endpoint url #:model mdl #:api-key key
                              #:temperature temp #:on-content tap #:response-format rf) msgs)))
     (when finish-reason (set-box! finish-reason streamed-reason))
     (define text (get-output-string acc))
     ;; the provider's own count is not available on this wire, so the row's
     ;; `tokens_used` is the estimate the caller is metered on — the same number,
     ;; so the log cannot disagree with the ledger
     (define tokens (estimate-tokens prompt-text text))
     (log-model-request! #:executor executor #:transport "stream" #:model mdl #:endpoint url
                         #:messages msgs #:tokens tokens #:status "ok" #:ms (ms-since started))
     (values tokens text)]))
