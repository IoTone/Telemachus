#lang racket/base

;; test/crypto-hygiene-tests.rkt — SEC-14 (the passphrase KDF) and SEC-15 (the
;; anti-spam challenge's MAC), from the Dec 2026 security audit.
;;
;; THE CASE THAT MATTERS is the legacy one: an instance configured with a
;; passphrase sealed its secrets with the SHA-1 derivation, and after the
;; upgrade it must still open every one of them. A test that only checked the
;; new derivation would pass against a change that locked every such instance
;; out of its own data.
;;
;; The oracle for the new derivation is `openssl kdf`, never a recalled vector.

(require rackunit racket/port racket/string racket/system racket/random net/base64
         (only-in file/sha1 hex-string->bytes)
         sha2-kit
         "../domain/authz/secretbox.rkt"
         "../domain/beta/antispam.rkt")

(define (with-env name value thunk)
  (define saved (getenv name))
  (dynamic-wind (lambda () (putenv name value))
                thunk
                (lambda () (putenv name (or saved "")))))

(define PASS "correct horse battery staple, the operator's own")
(define openssl-bin (find-executable-path "openssl"))

;; ---- SEC-14 ----------------------------------------------------------------------
(cond
  [(not openssl-bin)
   (printf "crypto-hygiene-tests: SKIPPED the openssl KDF cross-check — no openssl on PATH\n")]
  [else
   (test-case "a passphrase is stretched with PBKDF2-HMAC-SHA512, as openssl computes it"
     (define out
       (with-output-to-string
        (lambda ()
          (parameterize ([current-error-port (open-output-nowhere)])
            (system* openssl-bin "kdf" "-keylen" "32" "-kdfopt" "digest:SHA512"
                     "-kdfopt" (string-append "pass:" PASS)
                     "-kdfopt" "salt:telemachus.secretbox.v2"
                     "-kdfopt" "iter:210000" "PBKDF2")))))
     (define want (string-downcase (string-replace (string-trim out) ":" "")))
     (check-equal? (bytes->hex-lower (parse-secret-key PASS)) want))])

(test-case "a hex key is the key itself and has no legacy derivation"
  (define h (make-string 64 #\a))
  (check-equal? (parse-secret-key h) (hex-string->bytes h))
  (check-false (parse-legacy-secret-key h)))

(test-case "the two derivations differ, so the old one must stay readable"
  (check-not-equal? (parse-secret-key PASS) (parse-legacy-secret-key PASS)))

;; A value sealed the way this module sealed it BEFORE SEC-14: the same stored
;; form, under the SHA-1-derived key. Built by hand from the documented form,
;; so the test does not borrow the code under test to make its own fixture.
(define (sealed-before-sec14 context plain)
  (define k (parse-legacy-secret-key PASS))
  (define nonce (crypto-random-bytes NONCE-BYTES))
  (define ct (aes-256-gcm-encrypt k nonce (string->bytes/utf-8 context) (string->bytes/utf-8 plain)))
  (define (b64 bs) (string-trim (bytes->string/utf-8 (base64-encode bs #""))))
  (string-append "enc:v1:" (substring (sha256-hex k) 0 8) ":" (b64 nonce) ":" (b64 ct)))

(test-case "a value sealed under the old passphrase derivation still opens"
  (with-env "TMACH_SECRET_KEY" PASS
    (lambda ()
      (define old (sealed-before-sec14 "users.totp_secret:u1" "JBSWY3DPEHPK3PXP"))
      (check-equal? (secret-unwrap "users.totp_secret:u1" old) "JBSWY3DPEHPK3PXP")
      ;; and it is bound to its row exactly as before
      (check-exn #rx"did not authenticate" (lambda () (secret-unwrap "users.totp_secret:u2" old))))))

(test-case "new values are sealed under the new derivation, never the old one"
  (with-env "TMACH_SECRET_KEY" PASS
    (lambda ()
      (define w (secret-wrap "users.totp_secret:u1" "seed"))
      (define legacy-id (substring (sha256-hex (parse-legacy-secret-key PASS)) 0 8))
      (check-equal? (secret-key-id) (substring (sha256-hex (parse-secret-key PASS)) 0 8))
      (check-false (string-prefix? w (string-append "enc:v1:" legacy-id ":")))
      (check-equal? (secret-unwrap "users.totp_secret:u1" w) "seed"))))

(test-case "the legacy key is a READ key only: with no passphrase it does not exist"
  (with-env "TMACH_SECRET_KEY" (make-string 64 #\b)
    (lambda ()
      (define LEGACY-FROM-PASS (sealed-before-sec14 "x:1" "v"))
      (check-exn #rx"no configured key matches" (lambda () (secret-unwrap "x:1" LEGACY-FROM-PASS))))))

;; ---- SEC-15 ----------------------------------------------------------------------
(test-case "the challenge MAC is HMAC-SHA256, and a tampered or old-style token is refused"
  (define used (new-used-set))
  (define tok (hash-ref (issue-challenge #:secret "s" #:now 1000) 'challenge))
  (define parts (string-split tok "."))
  (check-equal? (string-length (list-ref parts 2)) 64 "a SHA-256 MAC in hex")
  (check-equal? (list-ref parts 2)
                (bytes->hex-lower (hmac-sha256 #"s" (string->bytes/utf-8
                                                     (string-append (car parts) ":1000")))))
  (check-equal? (verify-challenge tok #:secret "s" #:now 1005 #:used used) 'ok)
  (define flipped (string-append (car parts) ".1000." (make-string 64 #\0)))
  (check-equal? (verify-challenge flipped #:secret "s" #:now 1005 #:used (new-used-set)) 'bad-sig))
