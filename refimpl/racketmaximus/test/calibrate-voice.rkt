#lang racket/base

;; test/calibrate-voice.rkt — measuring speech engines for voice agents
;; (docs/design/voice-agents.md, slice 0, decision VAG-5).
;;
;; NOT a suite, and deliberately not named `*-tests.rkt`: it needs live speech
;; and chat servers. `calibrate-retrieval.rkt` lives here on the same terms.
;;
;;   racket test/calibrate-voice.rkt \
;;     --stt-url  http://127.0.0.1:8961/v1/audio/transcriptions \
;;     --tts-url  http://127.0.0.1:8962/v1/audio/speech \
;;     --voice-en en_US-lessac-medium --voice-ja ja_JP-hi_fi_captain-medium \
;;     --chat-url http://127.0.0.1:11434/v1/chat/completions --chat-model qwen2.5:7b-instruct
;;
;; THE PLATFORM DOES NOT PICK AN ENGINE (VAG-5, VAG-15). This is the tool a
;; deployer runs on their own hardware, in their own languages, to pick one.
;; It speaks the OpenAI-compatible speech paths and nothing engine-specific.
;;
;; WHAT IT MEASURES, per language:
;;   - text to speech: seconds to synthesise each utterance, and the real-time
;;     factor (seconds of work per second of audio; lower is faster);
;;   - speech to text: seconds to transcribe, the real-time factor, and the
;;     error rate against the text that was spoken — by WORD for a language
;;     written with spaces, by CHARACTER otherwise;
;;   - the whole loop: transcribe the utterance, ask the chat model, and
;;     synthesise the FIRST SENTENCE of its reply. The total is "end of speech
;;     to the first audible word", which is what decides whether a turn feels
;;     like a conversation.
;;
;; WHAT IT CANNOT MEASURE, stated up front:
;;   - With no --recordings, the speech the STT engine hears was made by the
;;     TTS engine under test. Synthetic speech is clean and easy, so the error
;;     rate is a FLOOR, and it is a property of the PAIR. Pass --recordings
;;     <dir> holding <id>.<lang>.wav files of real people for a figure about
;;     the STT engine alone.
;;   - The error rate is strict about spelling, so "7" for "seven" and a
;;     homophone written with different characters (四半期 / 市販機) both count
;;     as errors although nothing was misheard. Every mismatch is printed with
;;     --show so a reader can judge.
;;   - Whether the speech SOUNDS good. That is a person listening; --keep <dir>
;;     saves every synthesised file for it.
;;   - Eight utterances are for comparing engines on one box, not for quoting.

(require racket/cmdline racket/list racket/string racket/port racket/file
         json net/url net/http-client)

(define stt-url #f) (define tts-url #f) (define chat-url #f)
(define chat-model "qwen2.5:7b") (define stt-model "whisper-1") (define tts-model "tts-1")
(define voices (make-hash)) (define langs '("en" "ja"))
(define recordings #f) (define keep #f) (define show? #f) (define out #f)
(define fixtures "test/voice-calibration.json")

(command-line
 #:once-each
 ["--stt-url" u "OpenAI-compatible /v1/audio/transcriptions" (set! stt-url u)]
 ["--tts-url" u "OpenAI-compatible /v1/audio/speech" (set! tts-url u)]
 ["--chat-url" u "OpenAI-compatible /v1/chat/completions (optional: the whole loop)" (set! chat-url u)]
 ["--chat-model" m "chat model name" (set! chat-model m)]
 ["--stt-model" m "model name sent to the STT endpoint" (set! stt-model m)]
 ["--tts-model" m "model name sent to the TTS endpoint" (set! tts-model m)]
 ["--voice-en" v "voice for English" (hash-set! voices "en" v)]
 ["--voice-ja" v "voice for Japanese" (hash-set! voices "ja" v)]
 ["--langs" l "comma-separated languages (default en,ja)" (set! langs (string-split l ","))]
 ["--fixtures" f "utterance file" (set! fixtures f)]
 ["--recordings" d "directory of <id>.<lang>.wav spoken by people" (set! recordings d)]
 ["--keep" d "save synthesised audio here, to listen to" (set! keep d)]
 ["--show" "print every transcript that differs from what was spoken" (set! show? #t)]
 ["--out" f "also write the results as JSON" (set! out f)])

(unless stt-url (raise-user-error "calibrate-voice: --stt-url is required"))
(unless (or tts-url recordings)
  (raise-user-error "calibrate-voice: give --tts-url, --recordings, or both"))

;; ---------- HTTP ----------
(define (now) (current-inexact-milliseconds))

(define (request url-str method headers body)
  (define u (string->url url-str))
  (define-values (status hs in)
    (http-sendrecv (url-host u)
                   (string-append (if (null? (url-path u)) "/"
                                      (string-join (map path/param-path (url-path u)) "/" #:before-first "/")))
                   #:port (or (url-port u) (if (equal? (url-scheme u) "https") 443 80))
                   #:ssl? (equal? (url-scheme u) "https")
                   #:method method #:headers headers #:data body))
  (values (string->number (cadr (string-split (bytes->string/utf-8 status)))) in))

(define (post-json url-str jsexpr)
  (request url-str "POST" '("Content-Type: application/json") (jsexpr->bytes jsexpr)))

(define (fail-on status in what)
  (unless (= status 200)
    (define detail (port->string in)) (close-input-port in)
    (raise-user-error (format "~a answered ~a: ~a" what status
                              (if (> (string-length detail) 300) (substring detail 0 300) detail)))))

;; ---------- the two speech calls ----------
(define (speak text lang)
  (define t0 (now))
  (define-values (status in)
    (post-json tts-url (hasheq 'model tts-model 'input text 'response_format "wav"
                               'voice (hash-ref voices lang "alloy"))))
  (fail-on status in "the TTS endpoint")
  (define wav (port->bytes in)) (close-input-port in)
  (values wav (/ (- (now) t0) 1000.0)))

(define (transcribe wav lang)
  (define b "----tmachvoicecal7d1f")
  (define (field k v) (string->bytes/utf-8
                       (format "--~a\r\nContent-Disposition: form-data; name=\"~a\"\r\n\r\n~a\r\n" b k v)))
  (define body
    (bytes-append (field "model" stt-model) (field "language" lang) (field "response_format" "json")
                  (string->bytes/utf-8
                   (format "--~a\r\nContent-Disposition: form-data; name=\"file\"; filename=\"u.wav\"\r\nContent-Type: audio/wav\r\n\r\n" b))
                  wav (string->bytes/utf-8 (format "\r\n--~a--\r\n" b))))
  (define t0 (now))
  (define-values (status in)
    (request stt-url "POST" (list (format "Content-Type: multipart/form-data; boundary=~a" b)) body))
  (fail-on status in "the STT endpoint")
  (define j (read-json in)) (close-input-port in)
  (values (if (hash? j) (hash-ref j 'text "") "") (/ (- (now) t0) 1000.0)))

;; A canonical WAV's length: bytes after the header over the byte rate. Good
;; enough for a real-time factor; a file with extra chunks reads slightly long.
(define (wav-seconds wav)
  (if (and (> (bytes-length wav) 44) (equal? (subbytes wav 0 4) #"RIFF"))
      (let ([rate (integer-bytes->integer wav #f #f 28 32)])
        (if (positive? rate) (/ (- (bytes-length wav) 44) (exact->inexact rate)) 0.0))
      0.0))

;; ---------- the chat call: seconds to the end of the first sentence ----------
(define sentence-end #px"[.!?。！？](\\s|$)|[。！？]")

(define (first-sentence text lang)
  ;; The clock starts BEFORE the request: a server may hold its headers until
  ;; the first token, so a timer started after them reads zero.
  (define t0 (now))
  (define-values (status in)
    (post-json chat-url
               (hasheq 'model chat-model 'stream #t 'temperature 0
                       'messages (list (hasheq 'role "system"
                                               'content (if (equal? lang "ja")
                                                            "あなたは音声アシスタントです。短く、話し言葉で答えてください。"
                                                            "You are a voice assistant. Answer briefly, in plain spoken sentences."))
                                       (hasheq 'role "user" 'content text)))))
  (fail-on status in "the chat endpoint")
  (let loop ([acc ""] [first-token #f])
    (define line (read-line in 'any))
    (cond
      [(eof-object? line) (close-input-port in)
                          (values acc (/ (- (now) t0) 1000.0) (or first-token 0.0))]
      [(and (> (string-length line) 6) (string=? (substring line 0 6) "data: ")
            (not (string=? (string-trim (substring line 6)) "[DONE]")))
       (define j (with-handlers ([void (lambda (_) #f)]) (string->jsexpr (substring line 6))))
       (define piece
         (or (and (hash? j) (pair? (hash-ref j 'choices '()))
                  (let ([d (hash-ref (car (hash-ref j 'choices)) 'delta (hasheq))])
                    (and (hash? d) (string? (hash-ref d 'content #f)) (hash-ref d 'content))))
             ""))
       (define acc2 (string-append acc piece))
       (define ft (or first-token (and (positive? (string-length piece)) (/ (- (now) t0) 1000.0))))
       (define m (regexp-match-positions sentence-end acc2))
       (if (and m (> (cdar m) 8))
           (begin (close-input-port in)
                  (values (substring acc2 0 (cdar m)) (/ (- (now) t0) 1000.0) (or ft 0.0)))
           (loop acc2 ft))]
      [else (loop acc first-token)])))

;; ---------- error rate ----------
(define (normalize s)
  (string-trim (regexp-replace* #px"\\s+" (apply string-append (regexp-match* #px"\\p{L}|\\p{N}|\\s" (string-downcase s))) " ")))

(define (units s lang)
  (if (member lang '("ja" "zh" "th" "ko"))
      (map string (string->list (regexp-replace* #px"\\s" (normalize s) "")))
      (string-split (normalize s))))

(define (edit-distance a b)
  (define bv (list->vector b)) (define n (vector-length bv))
  (for/fold ([prev (build-vector (add1 n) values)] #:result (vector-ref prev n))
            ([x (in-list a)] [i (in-naturals 1)])
    (define cur (make-vector (add1 n) i))
    (for ([j (in-range 1 (add1 n))])
      (vector-set! cur j (min (add1 (vector-ref prev j)) (add1 (vector-ref cur (sub1 j)))
                              (+ (vector-ref prev (sub1 j)) (if (equal? x (vector-ref bv (sub1 j))) 0 1)))))
    cur))

;; ---------- the run ----------
(define utterances (hash-ref (call-with-input-file fixtures read-json) 'utterances))
(when keep (make-directory* keep))
(define (mean xs) (if (null? xs) #f (/ (apply + xs) (exact->inexact (length xs)))))
(define (fmt x [d 2]) (if x (real->decimal-string x d) "-"))

(define results
  (for/list ([lang (in-list langs)])
    (define rows
      (for/list ([u (in-list utterances)] #:when (hash-ref u (string->symbol lang) #f))
        (define id (hash-ref u 'id)) (define text (hash-ref u (string->symbol lang)))
        (define rec (and recordings (build-path recordings (format "~a.~a.wav" id lang))))
        (define-values (wav tts-s)
          (if (and rec (file-exists? rec)) (values (file->bytes rec) #f) (speak text lang)))
        (when (and keep tts-s)
          (call-with-output-file (build-path keep (format "~a.~a.wav" id lang)) #:exists 'truncate
            (lambda (o) (write-bytes wav o))))
        (define dur (wav-seconds wav))
        (define-values (heard stt-s) (transcribe wav lang))
        (define ref (units text lang)) (define hyp (units heard lang))
        (define errs (edit-distance ref hyp))
        (when (and show? (positive? errs))
          (printf "  [~a ~a] spoken: ~a\n            heard:  ~a\n" lang id text (string-trim (regexp-replace* #px"\\s+" heard " "))))
        (define-values (reply chat-s first-token-s reply-tts-s)
          (if (and chat-url tts-url)
              (let-values ([(r c ft) (first-sentence heard lang)])
                (let-values ([(_w s) (speak r lang)]) (values r c ft s)))
              (values #f #f #f #f)))
        (hasheq 'id id 'audio_s dur 'tts_s (or tts-s 'null) 'stt_s stt-s
                'errors errs 'units (length ref)
                'chat_first_token_s (or first-token-s 'null) 'chat_first_sentence_s (or chat-s 'null)
                'reply_tts_s (or reply-tts-s 'null) 'reply (or reply 'null)
                'loop_s (if chat-s (+ stt-s chat-s reply-tts-s) 'null))))
    (define (col k) (filter real? (map (lambda (r) (hash-ref r k)) rows)))
    (define audio (apply + (col 'audio_s)))
    (hasheq 'lang lang 'rows rows 'n (length rows)
            'error_rate (let ([u (apply + (col 'units))]) (if (zero? u) 'null (/ (apply + (col 'errors)) (exact->inexact u))))
            'error_unit (if (member lang '("ja" "zh" "th" "ko")) "character" "word")
            'tts_mean_s (or (mean (col 'tts_s)) 'null)
            'tts_rtf (if (and (pair? (col 'tts_s)) (positive? audio)) (/ (apply + (col 'tts_s)) audio) 'null)
            'stt_mean_s (or (mean (col 'stt_s)) 'null)
            'stt_rtf (if (positive? audio) (/ (apply + (col 'stt_s)) audio) 'null)
            'chat_first_token_mean_s (or (mean (col 'chat_first_token_s)) 'null)
            'chat_first_sentence_mean_s (or (mean (col 'chat_first_sentence_s)) 'null)
            'reply_tts_mean_s (or (mean (col 'reply_tts_s)) 'null)
            'loop_mean_s (or (mean (col 'loop_s)) 'null)
            'loop_max_s (if (null? (col 'loop_s)) 'null (apply max (col 'loop_s))))))

(define (num r k) (let ([v (hash-ref r k)]) (and (real? v) v)))
(printf "\nspeech source: ~a\n" (if recordings (format "recordings in ~a (TTS for any that are missing)" recordings) "the TTS engine under test (error rate is a floor)"))
(printf "\n~a\n" "lang  n  error-rate        tts mean  tts rtf  stt mean  stt rtf")
(for ([r (in-list results)])
  (printf "~a    ~a  ~a% by ~a  ~as    ~a    ~as    ~a\n"
          (hash-ref r 'lang) (hash-ref r 'n)
          (fmt (and (num r 'error_rate) (* 100 (num r 'error_rate))) 1) (hash-ref r 'error_unit)
          (fmt (num r 'tts_mean_s)) (fmt (num r 'tts_rtf) 3) (fmt (num r 'stt_mean_s)) (fmt (num r 'stt_rtf) 3)))
(when (and chat-url tts-url)
  (printf "\nthe whole loop with ~a: end of speech to first audible word\n" chat-model)
  (printf "lang  stt     first token  first sentence  its speech  total mean  total worst\n")
  (for ([r (in-list results)])
    (printf "~a    ~as   ~as        ~as           ~as       ~as       ~as\n"
            (hash-ref r 'lang) (fmt (num r 'stt_mean_s)) (fmt (num r 'chat_first_token_mean_s))
            (fmt (num r 'chat_first_sentence_mean_s)) (fmt (num r 'reply_tts_mean_s))
            (fmt (num r 'loop_mean_s)) (fmt (num r 'loop_max_s)))))
(when out
  (call-with-output-file out #:exists 'truncate
    (lambda (o) (write-json (hasheq 'stt_url stt-url 'tts_url (or tts-url 'null) 'chat_model (if chat-url chat-model 'null)
                                    'results results) o)))
  (printf "\nwrote ~a\n" out))
