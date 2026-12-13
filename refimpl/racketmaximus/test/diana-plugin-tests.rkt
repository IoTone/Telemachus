#lang racket/base
;; The Diana plugin's pure halves: the WAV framing both ways, and the device's
;; Gemini tool declarations becoming OpenAI's. The routes themselves need a model,
;; a transcriber and a speech server, so they are driven over HTTP by
;; test/diana-smoke.py against a staged instance (scripts/stage-voice.sh).
(require rackunit json racket/string
         (only-in "../plugins/diana/main.rkt" pcm->wav wav->pcm normalize-tools routes
                  gemini->messages drop-heard-line tidy-reply mime-rate plain-words
                  corpus-prefix spoken-text compose-ask fit-passages prompt-token-estimate answer-voice
                  answer-entities))

(test-case "pcm->wav then wav->pcm gives back the samples, the rate, mono and 16 bits"
  (define pcm (apply bytes (for/list ([i (in-range 200)]) (modulo (* i 7) 256))))
  (define wav (pcm->wav pcm 16000))
  (check-equal? (bytes-length wav) (+ 44 200))
  (check-equal? (subbytes wav 0 4) #"RIFF")
  (define-values (out rate ch bits) (wav->pcm wav))
  (check-equal? out pcm)
  (check-equal? rate 16000)
  (check-equal? ch 1)
  (check-equal? bits 16))

(test-case "wav->pcm walks past a chunk before the data, and a short data size means the rest"
  (define pcm #"\1\2\3\4\5\6")
  (define base (pcm->wav pcm 24000))
  ;; insert a LIST chunk between fmt and data, and give data an oversized length
  (define list-chunk (bytes-append #"LIST" (integer->integer-bytes 4 4 #f #f) #"INFO"))
  (define data-at 36)
  (define wav (bytes-append (subbytes base 0 data-at) list-chunk
                            #"data" (integer->integer-bytes #xFFFFFFFF 4 #f #f) pcm))
  (define-values (out rate _c _b) (wav->pcm wav))
  (check-equal? out pcm)
  (check-equal? rate 24000))

(test-case "wav->pcm refuses something that is not a WAV, by name"
  (check-exn #rx"not answer with a WAV" (lambda () (wav->pcm #"{\"error\":\"x\"}")))
  (check-exn #rx"no data chunk" (lambda () (wav->pcm (subbytes (pcm->wav #"ab" 8000) 0 36)))))

(test-case "Gemini declarations become OpenAI tools, with the types lower-cased"
  (define gemini
    (string->jsexpr
     (string-append "[{\"functionDeclarations\":["
                    "{\"name\":\"set_timer\",\"description\":\"d\",\"parameters\":{\"type\":\"OBJECT\","
                    "\"properties\":{\"seconds\":{\"type\":\"INTEGER\"},\"label\":{\"type\":\"STRING\"}},"
                    "\"required\":[\"seconds\"]}},"
                    "{\"name\":\"get_device_status\",\"description\":\"s\",\"parameters\":{\"type\":\"OBJECT\",\"properties\":{}}}]}]")))
  (define out (normalize-tools gemini))
  (check-equal? (length out) 2)
  (define t (car out))
  (check-equal? (hash-ref t 'type) "function")
  (define f (hash-ref t 'function))
  (check-equal? (hash-ref f 'name) "set_timer")
  (check-equal? (hash-ref (hash-ref f 'parameters) 'type) "object")
  (check-equal? (hash-ref (hash-ref (hash-ref (hash-ref f 'parameters) 'properties) 'seconds) 'type) "integer")
  ;; the property NAMED type is a name, not a type: only a `type` key's value is lowered
  (check-equal? (hash-ref (hash-ref f 'parameters) 'required) '("seconds")))

(test-case "OpenAI tools pass through, bare declarations are wrapped, junk is dropped"
  (define openai (hasheq 'type "function" 'function (hasheq 'name "a" 'parameters (hasheq 'type "object"))))
  (define bare (hasheq 'name "b" 'parameters (hasheq 'type "OBJECT")))
  (define out (normalize-tools (list openai bare 7 (hasheq 'nope 1))))
  (check-equal? (map (lambda (t) (hash-ref (hash-ref t 'function) 'name)) out) '("a" "b"))
  (check-equal? (hash-ref (hash-ref (hash-ref (cadr out) 'function) 'parameters) 'type) "object")
  (check-equal? (normalize-tools "not a list") '()))

(test-case "the nine routes, each needing chat:use"
  (check-equal? (map (lambda (r) (list (car r) (cadr r) (caddr r))) routes)
                '(("POST" "/turn" "chat:use") ("POST" "/speak" "chat:use") ("POST" "/transcribe" "chat:use")
                  ("GET" "/corpora" "chat:use") ("POST" "/ask" "chat:use") ("POST" "/warm" "chat:use")
                  ("POST" "/gemini/generate" "chat:use") ("POST" "/gemini/speak" "chat:use")
                  ("POST" "/gemini/transcribe" "chat:use"))))

(test-case "Gemini contents become OpenAI messages, tool calls and responses paired by id"
  (define contents
    (string->jsexpr
     (string-append
      "[{\"role\":\"user\",\"parts\":[{\"text\":\"[voice message] set a timer\"}]},"
      "{\"role\":\"model\",\"parts\":[{\"text\":\">> set a timer\"},"
      "{\"functionCall\":{\"name\":\"set_timer\",\"id\":\"call_7\",\"args\":{\"seconds\":60}}}]},"
      "{\"role\":\"user\",\"parts\":[{\"functionResponse\":{\"name\":\"set_timer\",\"id\":\"call_7\","
      "\"response\":{\"result\":\"ok\"}}}]},"
      "{\"role\":\"user\",\"parts\":[{\"inlineData\":{\"mimeType\":\"audio/L16;rate=16000\",\"data\":\"AAAA\"}},"
      "{\"text\":\"[now: 18:44]\"}]}]")))
  (define-values (msgs audio) (gemini->messages contents))
  (check-equal? (map (lambda (m) (hash-ref m 'role)) msgs) '("user" "assistant" "tool" "user"))
  (define call (car (hash-ref (cadr msgs) 'tool_calls)))
  (check-equal? (hash-ref call 'id) "call_7")
  (check-equal? (string->jsexpr (hash-ref (hash-ref call 'function) 'arguments)) (hasheq 'seconds 60))
  (check-equal? (hash-ref (caddr msgs) 'tool_call_id) "call_7")
  (check-equal? (hash-ref (cadddr msgs) 'content) "[now: 18:44]")
  (check-equal? (hash-ref audio 'data) "AAAA"))

(test-case "audio only counts in the last turn, and a turn that is only audio adds no empty message"
  (define-values (msgs audio)
    (gemini->messages (list (hasheq 'role "user" 'parts (list (hasheq 'inlineData (hasheq 'data "old"))))
                            (hasheq 'role "user" 'parts (list (hasheq 'inlineData (hasheq 'data "new")))))))
  (check-equal? (hash-ref audio 'data) "new")
  (check-equal? (length msgs) 1))

(test-case "a >> line the model wrote is dropped; the platform writes its own"
  (check-equal? (drop-heard-line ">> set a timer\nDone, sixty seconds.") "Done, sixty seconds.")
  (check-equal? (drop-heard-line ">> only the line") "")
  (check-equal? (drop-heard-line "No transcript here.") "No transcript here."))

(test-case "the rate comes from the mime type, the device's 16 kHz otherwise; wake words are plain"
  (check-equal? (mime-rate "audio/L16;rate=24000") 24000)
  (check-equal? (mime-rate "audio/L16") 16000)
  (check-equal? (mime-rate #f) 16000)
  (check-equal? (plain-words "  Diana, WAKE up!  ") "diana wake up")
  (check-equal? (plain-words "ダイアナ、起きて。") "ダイアナ 起きて"))

(test-case "the device's own markers are taken out of a model's words; the tag and the words stay"
  ;; the shapes qwen2.5:7b wrote on Diana's prompt, 2026-12-08
  (check-equal? (tidy-reply "((happy|en)) >> What do you call an alligator in a vest?")
                "((happy|en)) What do you call an alligator in a vest?")
  (check-equal? (tidy-reply "((playful|en)) Too many problems. >> (unclear)") "((playful|en)) Too many problems.")
  (check-equal? (tidy-reply "((happy|en)) How was your afternoon? >>") "((happy|en)) How was your afternoon?")
  (check-equal? (tidy-reply "((calm|en))\nA line break after the tag is left alone.")
                "((calm|en))\nA line break after the tag is left alone.")
  ;; a >> inside a sentence is somebody's words, not a marker
  (check-equal? (tidy-reply "((calm|en)) Use a >> b in the shell.") "((calm|en)) Use a >> b in the shell.")
  (check-equal? (tidy-reply "No tag here.") "No tag here."))

(test-case "a corpus is a key prefix with one spelling, and the whole team is not one"
  (check-equal? (corpus-prefix "pickleball") "pickleball/")
  (check-equal? (corpus-prefix "/pickleball/") "pickleball/")
  (check-equal? (corpus-prefix " sports/pickleball ") "sports/pickleball/")
  (for ([bad (list #f "" "   " "/" 7)])
    (check-exn #rx"corpus is required" (lambda () (corpus-prefix bad))))
  (for ([bad (list "../secret" "a/../b" "a\\b" (string #\a #\nul))])
    (check-exn #rx"not a key prefix" (lambda () (corpus-prefix bad)))))

(test-case "what is spoken carries no citation markers; the page keeps them"
  (check-equal? (spoken-text "The kitchen is seven feet deep [2]. You may not volley there [2][3].")
                "The kitchen is seven feet deep. You may not volley there.")
  (check-equal? (spoken-text "Games go to eleven [rules/scoring.md], win by two [1].")
                "Games go to eleven, win by two.")
  (check-equal? (spoken-text "No markers here.") "No markers here."))

(test-case "a question with kana asks for a Japanese answer; one without does not"
  (define ps (list (hasheq 'key "k/a.md" 'text "本文")))
  (check-true (string-suffix? (compose-ask "高野佐三郎とは誰ですか？" ps) "日本語で答えてください。"))
  (check-false (string-contains? (compose-ask "Who was Takano?" ps) "日本語"))
  (check-false (string-contains? (compose-ask "高野佐三郎" ps) "日本語") "kanji alone could be Chinese"))

(test-case "the prompt numbers each passage and names its key"
  (define s (compose-ask "how deep is the kitchen?"
                         (list (hasheq 'key "pickleball/court.md" 'text " Seven feet. ")
                               (hasheq 'key "pickleball/rules.md" 'text "No volleys."))))
  (check-regexp-match #rx"^Question: how deep is the kitchen\\?" s)
  (check-regexp-match #rx"1\\. \\[pickleball/court.md\\]\nSeven feet\\." s)
  (check-regexp-match #rx"2\\. \\[pickleball/rules.md\\]\nNo volleys\\." s))

(test-case "Japanese passages are cut to the window; English ones of the same length are not"
  ;; a 1,024-character chunk: about 260 tokens of English, about 1,024 of Japanese
  (define (ps ch) (for/list ([i (in-range 5)])
                    (hasheq 'key (format "k/~a.md" i) 'text (make-string 1024 ch))))
  (check-equal? (prompt-token-estimate "abcdefgh") 2)
  (check-equal? (prompt-token-estimate "剣道剣道") 4)
  (define en (fit-passages "what is zanshin?" '() (ps #\a) #:context 4096))
  (define ja (fit-passages "残心とは何ですか？" '() (ps #\剣) #:context 4096))
  (check-equal? (length en) 5)
  (check-true (< (length ja) 5) "five Japanese passages would overflow a 4,096-token window")
  (check-true (>= (length ja) 1))
  ;; what is kept is the best-scored prefix, in order
  (check-equal? (map (lambda (x) (hash-ref x 'key)) ja)
                (for/list ([i (in-range (length ja))]) (format "k/~a.md" i))))

(test-case "the best passage is kept even when it alone does not fit"
  (define big (list (hasheq 'key "k/0.md" 'text (make-string 9000 #\剣))
                    (hasheq 'key "k/1.md" 'text "short")))
  (check-equal? (map (lambda (x) (hash-ref x 'key)) (fit-passages "q" '() big #:context 4096))
                '("k/0.md")))

(test-case "a Japanese answer is spoken with TMACH_SPEECH_VOICE_JA; a named voice always wins"
  ;; tmach-env reads an empty value as absent, so "" is how this unsets it
  (define (with-env name v thunk)
    (define saved (getenv name))
    (dynamic-wind (lambda () (putenv name (or v "")))
                  thunk
                  (lambda () (putenv name (or saved "")))))
  (define (with-ja v thunk) (with-env "TMACH_SPEECH_VOICE_JA" v thunk))
  (with-ja "jf_alpha"
    (lambda ()
      (check-equal? (answer-voice #f "残心とは、技の後も気を抜かないことです。") "jf_alpha")
      (check-equal? (answer-voice #f "Zanshin is staying alert after the strike, 残心.") #f)
      (check-equal? (answer-voice "af_bella" "残心とは何ですか。") "af_bella")))
  (with-ja #f
    (lambda () (check-equal? (answer-voice #f "残心とは何ですか。") #f))))

(test-case "an answer links the entities it names, in the order it names them, once each"
  (define (e id name) (hasheq 'id id 'name name 'type "concept"))
  (define cands (list (e "1" "Kendo") (e "2" "Shinai") (e "3" "Bogu") (e "1" "Kendo")
                      (e "4" "剣道") (e "5" "道") (e "6" "Never mentioned")))
  (define got (answer-entities "A shinai is the bamboo sword of kendo; 剣道 uses bogu too." cands))
  (check-equal? (map (lambda (x) (hash-ref x 'name)) got) '("Shinai" "Kendo" "剣道" "Bogu")
                "case-insensitive, by first position, one per id, and only names she said")
  (check-false (member "道" (map (lambda (x) (hash-ref x 'name)) got))
               "a one-character name never matches: a single kanji would match half of any Japanese answer")
  (check-equal? (answer-entities "nothing here" cands) '())
  (check-equal? (length (answer-entities (string-append* (for/list ([i 12]) (format "n~a " i)))
                                         (for/list ([i 12]) (e (format "~a" i) (format "n~a" i)))))
                8 "at most eight links"))
