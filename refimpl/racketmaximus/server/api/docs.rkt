#lang racket/base

;; server/api/docs.rkt — the API described by the server that answers it (#227).
;;
;;   GET /api/openapi.json   OpenAPI 3.1 of the routes THIS instance has
;;   GET /llms.txt           a short guide for an agent, which cannot read all of that
;;   GET /docs/*path         a page for a person (static/docs/)
;;
;; The two descriptions want a token, because they carry the exact version and every
;; plugin installed here, and #11 keeps the version from strangers. The PAGE is public
;; and says nothing: it is a shell that asks for the description with the reader's own
;; session, exactly as the console's scripts are.

(provide ep-openapi ep-llms ep-docs-page)

(require web-kit web-server/http racket/list racket/string
         (only-in "../../config.rkt" app-version impl-root)
         (only-in "../../domain/agent/plugins.rkt" plugin-routes)
         (only-in "../../surface/csp.rkt" csp-header STRICT-BUNDLE-CSP)
         "../routes.rkt" "../openapi.rkt" "../kit.rkt")

;; Read per request rather than at boot: plugins load after this module does.
(define (model)
  (hasheq 'version app-version 'routes (route-rows ROUTES)
          'plugin_routes (plugin-route-rows (plugin-routes))))

(define (text body mime)
  (response/output #:mime-type mime
                   #:headers (list (make-header #"Cache-Control" #"private, no-store")
                                   (make-header #"Vary" #"Authorization, Accept-Language, X-Telemachus-Locale"))
                   (lambda (out) (write-string body out) (void))))

(define (ep-openapi req)
  (with-auth req (lambda (_p)
    (define m (model))
    (define tag (let ([t (query-param req "tag" "")]) (and (not (string=? t "")) t)))
    (define tags
      (sort (remove-duplicates
             (for/list ([r (in-list (append (hash-ref m 'routes) (hash-ref m 'plugin_routes)))])
               (oa-tag (hash-ref r 'path))))
            string<?))
    (cond
      [(and tag (not (member tag tags)))
       (json-response (hasheq 'error (format "no area called ~a" tag) 'tags tags) #:code 404)]
      [else
       (text (render-openapi m (prose-for (request-locale req) (locales-dir)) #:served? #t #:tag tag)
             #"application/json; charset=utf-8")]))))

(define (ep-llms req)
  (with-auth req (lambda (_p) (text (render-guide (model)) #"text/plain; charset=utf-8"))))

(define (ep-docs-page _req path)
  (define segs (let ([s (string-split path "/")]) (if (null? s) '("index.html") s)))
  (if (andmap safe-seg? segs)
      (serve-file (apply build-path impl-root "static" "docs" segs)
                  #:cache #"no-cache" #:headers (list (csp-header STRICT-BUNDLE-CSP)))
      (err "not found" 404)))
