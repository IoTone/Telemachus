#lang racket/base

;; domain/authz/secretbox.rkt — AES-256-GCM at rest for the secrets that cannot be
;; hashed (issue #19).
;;
;; WHAT THIS DEFENDS, EXACTLY. Passwords and API tokens are stored as hashes, so a
;; database dump reveals nothing usable. Three secrets cannot be: the two-factor
;; seed (TOTP is computed FROM it), the S3 credential secret (SigV4 is an HMAC
;; keyed by it, and an HMAC cannot be checked against a hash), and a push
;; executor's key. Those three used to sit in the clear, which made ONE dump —
;; a backup file, a replica, a `pg_dump` pasted into a ticket, a snapshot of the
;; database volume — enough to replay every one of them.
;;
;; The key lives in the environment (`TMACH_SECRET_KEY`, with the old
;; `TELEMACHUS_SECRET_KEY` still read — see key-for), never in the database. So this raises the bar for a DUMP and does nothing for a HOST: an
;; attacker who owns the process reads the key from its environment. That is a
;; narrow claim, and it is deliberately the whole claim — the threat in the issue
;; is a dump, and a dump is the thing that travels. Nothing here should be read as
;; protecting against someone who is already on the box.
;;
;; NOT DERIVED FROM `TELEMACHUS_SECRET`. The token pepper is rotatable on purpose
;; — rotating it signs everyone out, which is a fine emergency action. If the
;; secret key were the same value, that same action would render every stored
;; secret undecryptable. They are separate variables so the emergency actions stay
;; separate.
;;
;; STORAGE. A wrapped value is `enc:v1:<key-id>:<nonce b64>:<ciphertext+tag b64>`;
;; anything without that prefix is plaintext and is returned as-is, so an upgrade
;; needs no migration and rows encrypt themselves as they are rewritten (the
;; `telemachus-secrets rewrap` CLI does the rest). With no key configured, wrapping
;; is the identity — that is the "the database is trusted" position, still
;; available, but now chosen rather than merely inherited.
;;
;; BOUND TO ITS ROW. Every value is sealed with its column and row id as the
;; additional authenticated data, so a ciphertext lifted out of one row and pasted
;; into another fails to open. Without that, an attacker with WRITE access to the
;; database could move a known secret onto another principal's row.
;;
;; Correctness is pinned to the NIST GCM vectors in test/secretbox-tests.rkt, for
;; the same reason sha2.rkt pins its digests: we are not implementing the
;; algorithm, we are getting an FFI signature right, and a vector says so
;; immediately.

(require ffi/unsafe ffi/unsafe/define openssl/libcrypto
         racket/string racket/random net/base64
         (only-in file/sha1 bytes->hex-string)
         (only-in "crypto.rkt" pbkdf2-hmac-sha1)
         (only-in sha2-kit sha256 hmac-sha256)
         (only-in "../../config.rkt" tmach-env))

(provide aes-256-gcm-encrypt aes-256-gcm-decrypt
         secrets-enabled? secret-key-id secret-wrap secret-unwrap wrapped-secret?
         current-previous-secret-key parse-secret-key parse-legacy-secret-key
         secret-digest
         secret-wrap/bytes secret-unwrap/bytes wrapped-bytes? wrapped-bytes-key-id
         KEY-BYTES NONCE-BYTES)

(define KEY-BYTES 32)
(define NONCE-BYTES 12)          ; GCM's standard IV length — no EVP_CTRL_GCM_SET_IVLEN needed
(define TAG-BYTES 16)
(define EVP_CTRL_GCM_GET_TAG #x10)
(define EVP_CTRL_GCM_SET_TAG #x11)

(define-ffi-definer defcrypto libcrypto #:default-make-fail make-not-available)

(defcrypto EVP_aes_256_gcm        (_fun -> _pointer))
(defcrypto EVP_sha512             (_fun -> _pointer))
(defcrypto PKCS5_PBKDF2_HMAC      (_fun _bytes _int _bytes _int _int _pointer _int _bytes -> _int))
(defcrypto EVP_CIPHER_CTX_new     (_fun -> _pointer))
(defcrypto EVP_CIPHER_CTX_free    (_fun _pointer -> _void))
(defcrypto EVP_CIPHER_CTX_ctrl    (_fun _pointer _int _int _pointer -> _int))
(defcrypto EVP_EncryptInit_ex     (_fun _pointer _pointer _pointer _pointer _pointer -> _int))
;; The `int *outl` out-parameters are passed as an explicit buffer rather than as
;; `(_ptr o _int)`: the wrapper's multiple-value convention is easy to get subtly
;; wrong, and this is a place where "subtly wrong" means a truncated ciphertext.
(defcrypto EVP_EncryptUpdate      (_fun _pointer _pointer _pointer _pointer _int -> _int))
(defcrypto EVP_EncryptFinal_ex    (_fun _pointer _pointer _pointer -> _int))
(defcrypto EVP_DecryptInit_ex     (_fun _pointer _pointer _pointer _pointer _pointer -> _int))
(defcrypto EVP_DecryptUpdate      (_fun _pointer _pointer _pointer _pointer _int -> _int))
(defcrypto EVP_DecryptFinal_ex    (_fun _pointer _pointer _pointer -> _int))

(define (int-out) (malloc _int 'atomic))
(define (int-of p) (ptr-ref p _int))

(define (need-libcrypto!)
  (unless libcrypto
    (error 'secretbox (string-append
                       "libcrypto is unavailable, so stored secrets cannot be encrypted or read. "
                       "Run under `nix develop` or the nix-built package — see CLAUDE.md."))))

;; A cipher context is freed on every path, including an escaping exception —
;; these run per sign-in and per signed S3 request.
(define (call-with-cipher proc)
  (need-libcrypto!)
  (define ctx (EVP_CIPHER_CTX_new))
  (unless ctx (error 'secretbox "EVP_CIPHER_CTX_new failed"))
  (dynamic-wind void (lambda () (proc ctx)) (lambda () (EVP_CIPHER_CTX_free ctx))))

(define (check! r who) (unless (= r 1) (error 'secretbox "~a failed" who)))
(define (check-key! key)
  (unless (and (bytes? key) (= (bytes-length key) KEY-BYTES))
    (error 'secretbox "the key must be ~a bytes" KEY-BYTES)))

;; key × nonce × aad × plaintext -> ciphertext||tag
(define (aes-256-gcm-encrypt key nonce aad pt)
  (check-key! key)
  (unless (= (bytes-length nonce) NONCE-BYTES) (error 'secretbox "the nonce must be ~a bytes" NONCE-BYTES))
  (call-with-cipher
   (lambda (ctx)
     (define outl (int-out))
     (check! (EVP_EncryptInit_ex ctx (EVP_aes_256_gcm) #f key nonce) "EVP_EncryptInit_ex")
     (unless (zero? (bytes-length aad))
       (check! (EVP_EncryptUpdate ctx #f outl aad (bytes-length aad)) "EVP_EncryptUpdate (aad)"))
     (define out (make-bytes (max 1 (bytes-length pt))))
     (check! (EVP_EncryptUpdate ctx out outl pt (bytes-length pt)) "EVP_EncryptUpdate")
     (define n (int-of outl))
     (check! (EVP_EncryptFinal_ex ctx out outl) "EVP_EncryptFinal_ex")   ; GCM streams: 0 more bytes
     (define tag (make-bytes TAG-BYTES))
     (check! (EVP_CIPHER_CTX_ctrl ctx EVP_CTRL_GCM_GET_TAG TAG-BYTES tag) "EVP_CIPHER_CTX_ctrl (get tag)")
     (bytes-append (subbytes out 0 n) tag))))

;; key × nonce × aad × ciphertext||tag -> plaintext, or #f when it does not
;; authenticate (wrong key, wrong context, or tampered bytes — indistinguishable,
;; which is the point of an AEAD).
(define (aes-256-gcm-decrypt key nonce aad ct+tag)
  (check-key! key)
  (cond
    [(< (bytes-length ct+tag) TAG-BYTES) #f]
    [else
     (define n (- (bytes-length ct+tag) TAG-BYTES))
     (define ct (subbytes ct+tag 0 n))
     (define tag (subbytes ct+tag n))
     (call-with-cipher
      (lambda (ctx)
        (define outl (int-out))
        (check! (EVP_DecryptInit_ex ctx (EVP_aes_256_gcm) #f key nonce) "EVP_DecryptInit_ex")
        (unless (zero? (bytes-length aad))
          (check! (EVP_DecryptUpdate ctx #f outl aad (bytes-length aad)) "EVP_DecryptUpdate (aad)"))
        (define out (make-bytes (max 1 n)))
        (check! (EVP_DecryptUpdate ctx out outl ct n) "EVP_DecryptUpdate")
        (define outn (int-of outl))
        (check! (EVP_CIPHER_CTX_ctrl ctx EVP_CTRL_GCM_SET_TAG TAG-BYTES tag) "EVP_CIPHER_CTX_ctrl (set tag)")
        ;; the ONLY place authentication is decided: a bad tag, a wrong key or a
        ;; ciphertext moved between rows all land here as 0
        (and (= (EVP_DecryptFinal_ex ctx out outl) 1) (subbytes out 0 outn))))]))

;; ---- the configured key ------------------------------------------------------

;; 64 hex characters are the key itself; anything else is a passphrase, stretched.
;; Operators reach for a passphrase, and silently truncating one to 32 bytes would
;; hand them a key with far less entropy than it looks like it has.
;;
;; A passphrase is stretched with PBKDF2-HMAC-SHA512 (SEC-14). It was SHA-1
;; until Dec 2026: not broken for key derivation, but outside CNSA 2.0, which
;; NSA's PP-26-4956 asks for. The two derivations give DIFFERENT keys from the
;; same passphrase, so the SHA-1 one is kept as a READ-ONLY fallback
;; (`parse-legacy-secret-key`): a value sealed before the change still opens,
;; nothing new is sealed with it, and `telemachus-secrets rewrap` reseals the
;; old rows under the new key. A 64-hex key is the key itself and is unchanged.
(define KDF-SALT #"telemachus.secretbox.v1")      ; the legacy SHA-1 derivation
(define KDF-ITERS 200000)
(define KDF2-SALT #"telemachus.secretbox.v2")     ; PBKDF2-HMAC-SHA512
(define KDF2-ITERS 210000)                        ; OWASP's figure for SHA-512

(define (hex-key s)
  (and (regexp-match? #px"^[0-9a-fA-F]{64}$" (string-trim s))
       (let ([h (string-trim s)])
         (list->bytes (for/list ([i (in-range 0 64 2)])
                        (string->number (substring h i (+ i 2)) 16))))))

(define (pbkdf2-hmac-sha512 pass salt iters len)
  (unless libcrypto (error 'secretbox "libcrypto is unavailable, so a passphrase cannot be stretched"))
  (define out (make-bytes len))
  (unless (= 1 (PKCS5_PBKDF2_HMAC pass (bytes-length pass) salt (bytes-length salt)
                                  iters (EVP_sha512) len out))
    (error 'secretbox "PKCS5_PBKDF2_HMAC failed"))
  out)

(define (parse-secret-key s)
  (cond
    [(or (not s) (string=? (string-trim s) "")) #f]
    [(hex-key s) => values]
    [else (pbkdf2-hmac-sha512 (string->bytes/utf-8 s) KDF2-SALT KDF2-ITERS KEY-BYTES)]))

;; The key a passphrase gave before SEC-14, for READING only. #f for a hex key,
;; which never had a second derivation.
(define (parse-legacy-secret-key s)
  (cond
    [(or (not s) (string=? (string-trim s) "")) #f]
    [(hex-key s) #f]
    [else (pbkdf2-hmac-sha1 (string->bytes/utf-8 s) KDF-SALT KDF-ITERS KEY-BYTES)]))

;; Stretching a passphrase costs ~200k HMACs, so the parsed key is memoized — it is
;; read on every sign-in and every signed S3 request. Keyed by the RAW value, not
;; by the variable name: a cache that only remembered "this variable was read" would
;; pin whatever was set the first time, which is wrong in a test that sets a key,
;; and wrong in a process that is handed a rotated environment.
(define *keys* (make-hash))
;; The SUFFIX is the argument, so this goes through tmach-env like every other
;; operator variable and gets the dual read for free. It used to read the literal
;; `TMACH_SECRET_KEY` with a local getenv helper, which is the one shape #128 job 2
;; exists to forbid: a deployment that set only the old `TELEMACHUS_SECRET_KEY`
;; still started, but reported `"secrets":"plaintext"` and sealed nothing, silently.
;; The gate in test/env-names-tests.rkt could not see it either, because it matches
;; a call to getenv/env by name and this was a call to key-for. Both are fixed
;; together: the read goes through tmach-env, and the gate now names key-for.
(define (key-for suffix)
  (define raw (tmach-env suffix))
  (hash-ref! *keys* (cons suffix raw) (lambda () (parse-secret-key raw))))
(define (current-secret-key) (key-for "SECRET_KEY"))
;; the previous key, during a rotation: read with either, write with the current
(define (current-previous-secret-key) (key-for "SECRET_KEY_OLD"))

;; Every key a stored value may have been sealed with, for READING: the
;; current and previous keys, and the legacy SHA-1 derivations of either when
;; it is a passphrase. Writing always uses `current-secret-key`.
(define *legacy-keys* (make-hash))
(define (legacy-key-for suffix)
  (define raw (tmach-env suffix))
  (hash-ref! *legacy-keys* (cons suffix raw) (lambda () (parse-legacy-secret-key raw))))
(define (reading-keys)
  (filter values (list (current-secret-key) (current-previous-secret-key)
                       (legacy-key-for "SECRET_KEY") (legacy-key-for "SECRET_KEY_OLD"))))

(define (secrets-enabled?) (and (current-secret-key) #t))

;; Which key sealed a value: the first 8 hex of its SHA-256. It is a label, not a
;; secret — it says which key to try, so a rotation can read both.
(define (key-id k) (substring (bytes->hex-string (sha256 k)) 0 8))
(define (secret-key-id) (let ([k (current-secret-key)]) (and k (key-id k))))

;; ---- a digest of something we are NOT keeping (RED-18) -----------------------
;; "Store the prompt hash, never the prompt text" (issue #91 requirement 3) is
;; the right shape and a BARE SHA-256 is the wrong primitive for it. A short
;; prompt is reversible from a word list: `sha256("Arun Patel")` is the same
;; digest on every machine in the world, so a leaked request log plus a list of
;; names is a confirmation oracle over exactly the identifiers requirement 1
;; exists to keep out of a model request. The digest has to be comparable BY THIS
;; INSTANCE and by nobody else, which is what a keyed MAC gives and a hash does
;; not.
;;
;; So it lives HERE, beside the key, rather than in the module that wants it:
;; exporting the key bytes to let a caller HMAC with them would make this module
;; one of two homes for the key, and the whole argument for `secret-wrap` living
;; here is that there is only one.
;;
;; With NO key configured it is a plain SHA-256 and says so. That is the honest
;; failure: an instance in the documented plaintext-at-rest posture still gets a
;; digest it can compare with itself, and a digest that silently changed meaning
;; with the environment would be worse than one that reports which it is.
;;
;; -> (values hex alg key-id-or-#f)
(define DIGEST-LABEL #"telemachus.digest.v1\n")
(define (secret-digest domain s)
  (define msg (bytes-append DIGEST-LABEL (string->bytes/utf-8 domain) #"\n"
                            (if (bytes? s) s (string->bytes/utf-8 s))))
  (define k (current-secret-key))
  (cond
    [k (values (bytes->hex-string (hmac-sha256 k msg)) "hmac-sha256" (key-id k))]
    [else (values (bytes->hex-string (sha256 msg)) "sha256" #f)]))

;; ---- the stored form ---------------------------------------------------------

(define PREFIX "enc:v1:")
(define (wrapped-secret? s) (and (string? s) (string-prefix? s PREFIX)))
(define (b64 bs) (string-trim (bytes->string/utf-8 (base64-encode bs #""))))
(define (unb64 s) (base64-decode (string->bytes/utf-8 s)))

;; A context string binds the ciphertext to where it lives: "<table>.<column>:<id>".
(define (aad-for context) (string->bytes/utf-8 context))

;; plaintext -> the string to store. Identity when no key is configured.
(define (secret-wrap context plain)
  (define k (current-secret-key))
  (cond
    [(not k) plain]
    [(not (string? plain)) plain]
    [else
     (define nonce (crypto-random-bytes NONCE-BYTES))
     (define ct (aes-256-gcm-encrypt k nonce (aad-for context) (string->bytes/utf-8 plain)))
     (string-append PREFIX (key-id k) ":" (b64 nonce) ":" (b64 ct))]))

;; stored -> plaintext. A value that was never wrapped is returned unchanged, so a
;; database written before the key existed keeps working. A wrapped value that
;; will not open RAISES: a wrong key must look like a broken configuration, never
;; like an empty secret — an empty TOTP seed would silently disable someone's
;; second factor.
(define (secret-unwrap context stored)
  (cond
    [(not (wrapped-secret? stored)) stored]
    [else
     (define parts (string-split (substring stored (string-length PREFIX)) ":"))
     (unless (= (length parts) 3) (error 'secretbox "a stored secret is malformed"))
     (define kid (car parts))
     (define nonce (unb64 (cadr parts)))
     (define ct (unb64 (caddr parts)))
     (define candidates
       (for/list ([k (in-list (reading-keys))]
                  #:when (equal? (key-id k) kid))
         k))
     (when (null? candidates)
       (error 'secretbox
              (string-append "no configured key matches this stored secret (sealed by key " kid "). "
                             "Set TMACH_SECRET_KEY to it, or TMACH_SECRET_KEY_OLD while rotating.")))
     (define pt (for/or ([k (in-list candidates)]) (aes-256-gcm-decrypt k nonce (aad-for context) ct)))
     (unless pt
       (error 'secretbox
              (string-append "a stored secret did not authenticate for " context
                             " — the key is wrong, or the row has been tampered with")))
     (bytes->string/utf-8 pt)]))

;; ---- the stored form, FOR BYTES (issue #189 build-plan step 2; VEC-3, ENC-24) -
;;
;; `secret-wrap` IS A STRING API, AND THAT IS THE 51×. Everything it has ever
;; been asked to seal is text — a TOTP seed, an S3 secret, a job payload, a
;; document's extracted text — so base64 on the way out and UTF-8 on the way in
;; cost nothing anybody could measure. The biggest sealed value in the tree today
;; is a 200 KB extraction, 18 ms.
;;
;; A document vector is not text, and #189 measured what that costs. 29.3 MiB of
;; packed float32 through this module's string path:
;;
;;   `secret-unwrap` + `base64-decode`, as a string   2,240 ms   52.1 MiB stored
;;   `aes-256-gcm-decrypt` on the raw bytes               44 ms   29.3 MiB stored
;;
;; 51× and 1.8×, and NONE OF IT IS THE CIPHER — AES-GCM here runs at about
;; 665 MiB/s. It is base64 in, UTF-8 out, UTF-8 in, base64 out: four whole-buffer
;; conversions, two of which also inflate the thing being stored by a third. The
;; first reading of that measurement said "sealing makes a 10,000-vector scan
;; take 2.3 seconds", which was true and was about the wrong thing — batching the
;; scan into pages did not help, which is what said so.
;;
;; SO THIS IS A SECOND STORED FORM AND NOT A SECOND KEY, A SECOND CIPHER OR A
;; SECOND AAD RULE. Same `current-secret-key`, same AES-256-GCM, same 12-byte
;; nonce, same `aad-for` — so a column declared through `define-sealed-column`
;; with `#:bytes` is bound to its row by exactly the context string every other
;; sealed column is bound by (`sealed.rkt`'s compatibility surface, untouched).
;; What differs is only that nothing is converted: the ciphertext IS the stored
;; value.
;;
;; THE FRAME IS BINARY AND SELF-DESCRIBING, because the sniff has to work on
;; arbitrary bytes. `wrapped-secret?` can test a text prefix safely — a plaintext
;; TOTP seed does not begin "enc:v1:" — but a packed float32 vector may contain
;; any byte at all, so the question "is this row sealed?" cannot be answered by a
;; prefix alone. It is answered by the prefix AND the shape: 8 magic bytes, then
;; 8 bytes that must be lowercase hex (the key id), then a nonce and a ciphertext
;; long enough to carry a GCM tag. A plaintext blob that passes all three by
;; chance is about one in 2^75, and the remedy if that ever matters is a column
;; of its own saying which rows are sealed — which is step 4's to decide, where
;; the table is.
;;
;; The unseal is unconditional, like every other one here (ENC's rule): a row
;; sealed while `TMACH_ENCRYPT_CONTENT` was on must open after it is turned off,
;; or turning it off would lose exactly the data it was turned on to protect.
(define BYTES-MAGIC #"tmbenc01")
(define KID-BYTES 8)                     ; `key-id` is 8 hex characters, fixed
(define BYTES-HEADER (+ (bytes-length BYTES-MAGIC) KID-BYTES NONCE-BYTES))

(define (hex-byte? b)
  (or (and (>= b 48) (<= b 57)) (and (>= b 97) (<= b 102))))

(define (wrapped-bytes? bs)
  (and (bytes? bs)
       (>= (bytes-length bs) (+ BYTES-HEADER TAG-BYTES))
       (equal? (subbytes bs 0 (bytes-length BYTES-MAGIC)) BYTES-MAGIC)
       (for/and ([b (in-bytes bs (bytes-length BYTES-MAGIC) (+ (bytes-length BYTES-MAGIC) KID-BYTES))])
         (hex-byte? b))))

;; plaintext bytes -> the bytes to store. Identity with no key, and identity for
;; anything that is not bytes, so it is as total as `secret-wrap` is and a guard
;; at the call site would be the redundancy `sealed.rkt` dropped.

;; Which key sealed these bytes, or #f for a value that was never sealed. It is
;; exported for ONE caller that cannot do without it: `telemachus-secrets
;; rewrap` decides idempotence by asking "is this row already sealed by the
;; CURRENT key", and on the string path it answers that with a text prefix test
;; (`enc:v1:<kid>:`). A packed vector may contain any byte, so there is no prefix
;; to test — the key id has to be read out of the frame. Without this the CLI
;; would re-seal every binary row on every run, which is not merely wasteful: it
;; rewrites the whole column each time and makes "rewrapped 0 secret(s)" — the
;; line an operator reads to know a rotation is finished — impossible to reach.
(define (wrapped-bytes-key-id bs)
  (and (wrapped-bytes? bs)
       (let ([m (bytes-length BYTES-MAGIC)])
         (bytes->string/utf-8 (subbytes bs m (+ m KID-BYTES))))))

(define (secret-wrap/bytes context plain)
  (define k (current-secret-key))
  (cond
    [(not k) plain]
    [(not (bytes? plain)) plain]
    [else
     (define nonce (crypto-random-bytes NONCE-BYTES))
     (define ct (aes-256-gcm-encrypt k nonce (aad-for context) plain))
     (bytes-append BYTES-MAGIC (string->bytes/utf-8 (key-id k)) nonce ct)]))

;; stored bytes -> plaintext bytes. A value that was never wrapped comes back
;; unchanged; a wrapped value that will not open RAISES, and the message names
;; neither the plaintext, the ciphertext nor the key (#83's rule — the real
;; cause is a rotated key or a restored dump, and a message echoing what it could
;; not read would put in the log exactly what the column was sealed to keep out
;; of the database).
(define (secret-unwrap/bytes context stored)
  (cond
    [(not (wrapped-bytes? stored)) stored]
    [else
     (define m (bytes-length BYTES-MAGIC))
     (define kid (bytes->string/utf-8 (subbytes stored m (+ m KID-BYTES))))
     (define nonce (subbytes stored (+ m KID-BYTES) BYTES-HEADER))
     (define ct (subbytes stored BYTES-HEADER))
     (define candidates
       (for/list ([k (in-list (reading-keys))]
                  #:when (equal? (key-id k) kid))
         k))
     (when (null? candidates)
       (error 'secretbox
              (string-append "no configured key matches this sealed value (sealed by key " kid "). "
                             "Set TMACH_SECRET_KEY to it, or TMACH_SECRET_KEY_OLD while rotating.")))
     (define pt (for/or ([k (in-list candidates)]) (aes-256-gcm-decrypt k nonce (aad-for context) ct)))
     (unless pt
       (error 'secretbox
              (string-append "a sealed value did not authenticate for " context
                             " — the key is wrong, or the row has been tampered with")))
     pt]))
