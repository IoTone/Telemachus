#lang racket/base

;; test/plugin-csp-tests.rkt — the policy a plugin bundle page is served under
;; (0.13.0).
;;
;; The rule has two halves and they can fail independently:
;;
;;   1. WHAT is sent. Every bundle page gets the strict policy — no inline
;;      script, this origin only — unless the plugin's manifest declares the
;;      `"csp": "relaxed"` escape hatch, in which case it gets the baseline it
;;      has always had. A mode with no policy behind it must fail the plugin's
;;      LOAD rather than silently receive the wrong one.
;;   2. Whether the shipped pages can LIVE under it. A strict header over a page
;;      with an inline `<script>` is a page that does not work, so the four pages
;;      the platform ships are scanned: no inline script, no `on*=` attribute, and
;;      every `src` they name is a file that exists. That scan is what keeps the
;;      migration from rotting back the first time somebody adds a quick script
;;      block to a bundle.
;;
;; WHAT THIS FILE DOES NOT ESTABLISH: that a browser enforced the header. That is
;; a runtime fact and it is asserted where a real page is loaded — the console's
;; own CSP is proven by `test/e2e/validate.sh` failing on any console error, and
;; the bundle routes carry the same header mechanism. The header VALUE is what is
;; pinned here, plus `test/server-smoke.sh`'s assertion over HTTP.
;;
;;   raco test test/plugin-csp-tests.rkt

(require rackunit
         racket/file
         racket/list
         racket/path
         racket/runtime-path
         racket/set
         racket/string
         (only-in web-server/http header-field header-value)
         "../domain/agent/plugins.rkt"
         "../surface/csp.rkt")

(define-runtime-path plugins-dir "../plugins")
(define-runtime-path static-dir "../static")

(define (temp-plugin-dir manifest-body entry-body)
  (define root (make-temporary-file "tmx-csp-~a" 'directory))
  (define pdir (build-path root "zz-csp"))
  (make-directory pdir)
  (call-with-output-file (build-path pdir "plugin.json")
    (lambda (o) (write-string manifest-body o))
    #:exists 'truncate)
  (call-with-output-file (build-path pdir "main.rkt")
    (lambda (o) (write-string entry-body o))
    #:exists 'truncate)
  root)

(define GOOD-ENTRY "#lang racket/base\n(provide tools)\n(define tools '())\n")

;; The directives of a policy, as (name . value) pairs — so a test can ask what
;; `script-src` says without the answer being confused by `style-src`, which keeps
;; its `'unsafe-inline'` in BOTH policies on purpose.
(define (directives policy)
  (for/list ([part (in-list (string-split policy ";"))]
             #:unless (string=? (string-trim part) ""))
    (define toks (string-split (string-trim part)))
    (cons (car toks) (cdr toks))))

(define (directive policy name)
  (let ([hit (assoc name (directives policy))]) (and hit (cdr hit))))

;; ---------------------------------------------------------------------------
;; 1. the two policies, and the difference between them
(test-case "the strict bundle policy forbids inline script; the relaxed one permits it"
  (check-false (member "'unsafe-inline'" (directive STRICT-BUNDLE-CSP "script-src"))
               "the whole point: an inline <script> or an on* attribute cannot run")
  (check-true (and (member "'unsafe-inline'" (directive CONSOLE-CSP "script-src")) #t)
              "the escape hatch is today's policy, which does permit it")
  ;; …and both close the doors that matter regardless of which one a page gets
  (for ([p (in-list (list STRICT-BUNDLE-CSP CONSOLE-CSP))] [who (in-list '("strict" "relaxed"))])
    (check-equal? (directive p "object-src") '("'none'") (format "~a: object-src" who))
    (check-equal? (directive p "base-uri") '("'self'") (format "~a: base-uri" who))
    (check-equal? (directive p "frame-ancestors") '("'self'") (format "~a: frame-ancestors" who))
    (check-equal? (directive p "default-src") '("'self'") (format "~a: default-src" who)))
  ;; the strict policy reaches this origin only for script and connections, which
  ;; is what makes a CDN a non-answer
  (check-equal? (directive STRICT-BUNDLE-CSP "script-src") '("'self'"))
  (check-equal? (directive STRICT-BUNDLE-CSP "connect-src") '("'self'"))
  ;; style keeps its inline allowance in both, deliberately (a theme is written as
  ;; inline custom properties); asserting it here says the difference between the
  ;; policies is script, not style
  (check-true (and (member "'unsafe-inline'" (directive STRICT-BUNDLE-CSP "style-src")) #t)))

;; ---------------------------------------------------------------------------
;; 2. every mode has a policy, and nothing else does
(test-case "the closed vocabulary and the policies agree in both directions"
  (for ([m (in-list PLUGIN-CSP-MODES)])
    (check-true (string? (bundle-csp m)) (format "~a has a policy" m)))
  (check-exn exn:fail? (lambda () (bundle-csp 'nonexistent)))
  ;; the default is strict, and a shipped plugin that says nothing gets it
  (check-eq? PLUGIN-CSP-DEFAULT 'strict)
  (check-equal? PLUGIN-CSP-MODES '(strict relaxed models) "exactly three, and no fourth without a policy"))

;; the models policy is the strict one plus named hosts, and never inline script
(test-case "the models policy adds the model hosts and WebAssembly, and nothing inline"
  (define p MODELS-BUNDLE-CSP)
  (check-equal? (bundle-csp 'models) p)
  (for ([d (in-list '("script-src" "connect-src" "worker-src"))])
    (check-false (member "'unsafe-inline'" (directive p d)) d)
    (check-false (member "'unsafe-eval'" (directive p d)) d))
  (check-equal? (directive p "script-src") '("'self'" "'wasm-unsafe-eval'" "blob:" "https://cdn.jsdelivr.net"))
  (check-equal? (directive p "connect-src") (cons "'self'" MODEL-HOSTS))
  ;; a module worker's imports are judged by worker-src, so the CDN must be there too
  (check-equal? (directive p "worker-src") '("'self'" "blob:" "https://cdn.jsdelivr.net"))
  (check-false (member "*" (directive p "connect-src")) "no wildcard origin")
  (for ([d (in-list '("object-src" "base-uri" "frame-ancestors" "default-src"))]
        [want (in-list '(("'none'") ("'self'") ("'self'") ("'self'")))])
    (check-equal? (directive p d) want d))
  (check-eq? (check-csp! "p" (hasheq 'csp "models")) 'models))

;; Safari, in an isolated page, refuses these libraries as STATIC imports of a worker
;; (measured on an iPhone; Chrome loads both ways), so no speech ran there at all.
(test-case "the speech workers import their library dynamically"
  (for ([f (in-list '("voice.worker.js" "senses.worker.js"))])
    (define src (file->string (build-path plugins-dir "browser-worker" "landing" "workers" f)))
    (check-false (regexp-match? #px"(?m:^\\s*import\\s[^(])" src) f)
    (check-true (regexp-match? #rx"await import[(]" src) f)))

(test-case "a models page is cross-origin isolated, and no other bundle is"
  (define (names mode) (map header-field (bundle-headers mode)))
  (check-equal? (names 'models) '(#"Content-Security-Policy" #"Cross-Origin-Opener-Policy" #"Cross-Origin-Embedder-Policy"))
  (check-equal? (map header-value (cdr (bundle-headers 'models))) '(#"same-origin" #"require-corp"))
  (for ([m (in-list '(strict relaxed))])
    (check-equal? (names m) '(#"Content-Security-Policy") (format "~a" m))))

;; ---------------------------------------------------------------------------
;; 3. the manifest field, judged like every other one
(test-case "check-csp!: absent is strict, relaxed is accepted, anything else fails BY NAME"
  (check-eq? (check-csp! "p" (hasheq)) 'strict)
  (check-eq? (check-csp! "p" (hasheq 'csp "strict")) 'strict)
  (check-eq? (check-csp! "p" (hasheq 'csp "relaxed")) 'relaxed)
  (define msg
    (with-handlers ([exn:fail? exn-message])
      (check-csp! "acme" (hasheq 'csp "loose"))))
  ;; a refusal that does not say what IS allowed is a guessing game for the
  ;; plugin author, so both the offending value and the vocabulary are named
  (check-true (string? msg))
  (check-true (and (regexp-match? #rx"loose" msg) #t) (format "names the value: ~a" msg))
  (check-true (and (regexp-match? #rx"relaxed" msg) #t) (format "names the allowed modes: ~a" msg))
  ;; a non-string is refused too rather than coerced — `true` in JSON is not a mode
  (check-exn exn:fail? (lambda () (check-csp! "p" (hasheq 'csp #t)))))

;; ---------------------------------------------------------------------------
;; 4. a loaded plugin, and the listing an operator reads
(test-case "a manifest that declares relaxed is served the baseline; one that says nothing is strict"
  (define relaxed-dir
    (temp-plugin-dir
     "{\"id\":\"zz-csp\",\"name\":\"csp\",\"version\":\"9.9.9\",\"description\":\"t\",\"entry\":\"main.rkt\",\"csp\":\"relaxed\"}"
     GOOD-ENTRY))
  (load-plugins! (list plugins-dir relaxed-dir))
  (check-eq? (plugin-csp-mode "zz-csp") 'relaxed)
  (check-equal? (bundle-csp (plugin-csp-mode "zz-csp")) CONSOLE-CSP)
  (check-true (for/or ([p (in-list (loaded-plugins))])
                (and (string=? (hash-ref p 'id) "zz-csp")
                     (string=? (hash-ref p 'csp "?") "relaxed"))))
  ;; an UNLOADED plugin answers the default rather than raising: the routes 404
  ;; before they build a header, so the accessor must not be the thing that throws
  (check-eq? (plugin-csp-mode "no-such-plugin") 'strict)
  ;; a reload without the declaration must not keep the old mode — the second load
  ;; runs in the same process, and a stale entry is a page served under a policy
  ;; its plugin no longer asks for
  (call-with-output-file (build-path relaxed-dir "zz-csp" "plugin.json")
    (lambda (o) (write-string
                 "{\"id\":\"zz-csp\",\"name\":\"csp\",\"version\":\"9.9.9\",\"description\":\"t\",\"entry\":\"main.rkt\"}" o))
    #:exists 'truncate)
  (load-plugins! (list relaxed-dir))
  (check-eq? (plugin-csp-mode "zz-csp") 'strict)
  (delete-directory/files relaxed-dir)
  ;; the shipped set is strict, every one of them, except the one page that runs a
  ;; model in the browser — named, so a second plugin asking for it is a decision
  (load-plugins! (list plugins-dir))
  (for ([p (in-list (loaded-plugins))])
    (check-equal? (hash-ref p 'csp "?")
                  (if (string=? (hash-ref p 'id) "browser-worker") "models" "strict")
                  (format "~a's policy" (hash-ref p 'id)))))

;; ---------------------------------------------------------------------------
;; 5. the pages the platform ships can live under the policy it sends them
;;
;; Four pages: three authenticated bundles and the beta funnel's landing page,
;; which is served by the PUBLIC bundle route and carries the same policy. A
;; strict header over an inline block is a page that silently does nothing, so
;; this is the half that makes the header honest.
(define (html-pages dir)
  (cond
    [(not (directory-exists? dir)) '()]
    [else
     (for/list ([p (in-directory dir)]
                #:when (and (file-exists? p) (regexp-match? #rx"[.]html$" (path->string p))))
       (path->complete-path p))]))

;; AN HTML COMMENT IS NOT A SCRIPT, and a scan that reads one has failed its own
;; subject: the comments on these pages explain the policy and therefore MENTION
;; `<script>`. This is the tree's sixth appearance of a text scan reading its own
;; prose, so the remedy is the scan's — strip the comments, then look.
(define (page-markup html)
  (regexp-replace* #px"<!--[\\s\\S]*?-->" html ""))

;; THE SCRIPT TYPES A BROWSER EXECUTES. Everything else is a DATA BLOCK, and `script-src`
;; never sees one: HTML's "prepare the script element" returns with a null type before it
;; reaches the Content-Security-Policy step, so a data block needs no `src`, no nonce and no
;; hash, and a `src` on one is invalid markup rather than a fix. Four pages carry their corpus
;; as `<script type="application/json">`, and the first version of this gate demanded a `src`
;; on those too, which is a false positive that would have pushed somebody to break them.
(define JS-TYPES
  (set "" "text/javascript" "application/javascript" "text/ecmascript"
       "application/ecmascript" "module"))

(define (executable-script? tag)
  (define m (regexp-match #px"\\btype\\s*=\\s*\"([^\"]*)\"" tag))
  (cond
    [(not m) #t]
    [else (set-member? JS-TYPES
                       (string-downcase
                        (string-trim (car (string-split (cadr m) ";")))))]))

(define (page-scripts markup)
  ;; every `<script …>` open tag the browser would RUN, as its attribute text
  (filter executable-script? (regexp-match* #px"<script\\b[^>]*>" markup)))

(test-case "no shipped bundle page carries an inline script or an inline handler"
  (define pages
    (append* (for/list ([d (in-list (sort (map path->string (directory-list plugins-dir)) string<?))])
               (append (html-pages (build-path plugins-dir d "bundle"))
                       (html-pages (build-path plugins-dir d "landing"))))))
  (check-true (>= (length pages) 4) "the four pages this policy was migrated for")
  ;; EVERY offender, not the first. `check-true` raises, so a check inside a `for` ends the
  ;; test-case at the first failure: the first version of this gate reported one inline script
  ;; per run and would have needed one fix-and-rerun cycle per page. Collecting first and
  ;; asserting once means a run names every page that still has to change.
  (define inline-scripts '())
  (define inline-handlers '())
  (for ([p (in-list pages)])
    (define markup (page-markup (file->string p)))
    (define where (path->string p))
    ;; `.html` pages are the ones the bundle routes serve; an executable `<script>` with no
    ;; `src` is exactly what `script-src 'self'` refuses
    (for ([tag (in-list (page-scripts markup))] #:unless (regexp-match? #px"\\bsrc=" tag))
      (set! inline-scripts (cons (format "~a: ~a" where tag) inline-scripts)))
    ;; an `on*=` attribute is the other thing the policy refuses (and could not
    ;; authorize even with a nonce). `\son` needs the whitespace, so `content=`
    ;; inside a <meta> is not a false positive.
    (for ([m (in-list (regexp-match* #px"\\son[a-z]+\\s*=\\s*[\"']" markup))])
      (set! inline-handlers (cons (format "~a: ~a" where m) inline-handlers))))
  (check-equal? (reverse inline-scripts) '()
                "an inline script is refused by script-src 'self'; move it to a file")
  (check-equal? (reverse inline-handlers) '()
                "an inline handler is refused by script-src 'self' and no nonce can authorise it")
  (for ([p (in-list pages)])
    (define markup (page-markup (file->string p)))
    (define where (path->string p))
    ;; every same-bundle `src` names a file that is really there — a migration
    ;; that points at a script nobody wrote is a page that does not work either
    (for ([m (in-list (regexp-match* #px"<script\\b[^>]*\\bsrc=\"([^\"]+)\"" markup #:match-select cadr))])
      ;; THE CACHE TOKEN IS NOT PART OF THE NAME. These pages carry `?v=12` on their assets,
      ;; and the first version of this check looked for a file literally called
      ;; `jml-tool-context.js?v=12`, which never exists. It went unnoticed because the inline
      ;; -script check above aborted the test-case first; fixing that exposed this one.
      (define bare (car (string-split m "?")))
      (cond
        ;; TWO absolute routes, not one. `/beta-sdk.js` is the core SDK, and
        ;; `/beta/bundle/<plugin>/…` is a plugin's own PUBLIC landing bundle: a landing page is
        ;; served by the public bundle route, so its entry script is absolute by design. The
        ;; first version of this check allowed only the SDK and failed the plugin's landing
        ;; page for doing the one thing that page is for.
        ;;
        ;; The route maps to `plugins/<plugin>/landing/`, NOT `bundle/` (server/kit.rkt:347),
        ;; which is why the file is looked for there. Getting that wrong is how the second
        ;; version of this fix reported `entry.js` missing on a page that ships it.
        [(equal? bare "/beta-sdk.js")
         (check-true (file-exists? (build-path static-dir "beta-sdk.js")))]
        [(regexp-match #px"^/beta/bundle/([^/]+)/(.+)$" bare)
         => (lambda (m)
              (define f (build-path plugins-dir (cadr m) "landing" (caddr m)))
              (check-true (file-exists? f) (format "~a: script ~a is missing" where bare)))]
        ;; A THIRD: `/console/<path>`, the console's own script files (static/console/),
        ;; served public and same-origin. Diana's signed-in page loads the vendored d3 and the
        ;; force tree from there so the knowledge graph is drawn by ONE implementation.
        [(regexp-match #px"^/console/(.+)$" bare)
         => (lambda (m)
              (define f (build-path static-dir "console" (cadr m)))
              (check-true (file-exists? f) (format "~a: script ~a is missing" where bare)))]
        [(string-prefix? bare "/")
         (check-true #f (format "~a: absolute script ~a is not a route this policy knows" where bare))]
        [else
         (define f (build-path (path-only p) (string-replace bare "./" "")))
         (check-true (file-exists? f) (format "~a: script ~a is missing" where m))]))))

;; The gate above can only fail on a page that has the fault, so its own two rules are pinned
;; here. Both were wrong in the first version and neither would have been noticed: the data
;; block rule because no page had been fixed yet, and the cache-token rule because the inline
;; -script check aborted the test-case before it ran.
(test-case "the gate knows a data block from a script, and a cache token from a filename"
  ;; a data block is not a script: `script-src` never sees it, so it needs no `src`
  (check-false (executable-script? "<script type=\"application/json\">"))
  (check-false (executable-script? "<script id=\"corpus\" type=\"application/json\">"))
  (check-false (executable-script? "<script type=\"text/template\">"))
  ;; …and everything a browser runs is a script, however it is spelled
  (check-true (executable-script? "<script>"))
  (check-true (executable-script? "<script id=\"app\">"))
  (check-true (executable-script? "<script type=\"text/javascript\">"))
  (check-true (executable-script? "<script type=\"application/javascript\">"))
  (check-true (executable-script? "<script type=\"module\">"))
  ;; a MIME parameter does not make a JavaScript type into something else
  (check-true (executable-script? "<script type=\"text/javascript; charset=utf-8\">"))
  ;; the cache token is not part of the name the file is looked up by
  (check-equal? (car (string-split "jml-tool-context.js?v=12" "?")) "jml-tool-context.js")
  (check-equal? (car (string-split "entry.js" "?")) "entry.js"))
