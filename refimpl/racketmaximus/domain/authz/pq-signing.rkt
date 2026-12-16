#lang racket/base

;; domain/authz/pq-signing.rkt — ML-DSA-87 (FIPS 204) over libcrypto: the ONLY
;; signature anchor receipts carry (ANCHOR-16, which replaced ANCHOR-11's dual
;; signature).
;;
;; WHY. NSA's PP-26-4956 names EdDSA as not approved under CNSA 2.0 and asks
;; for ML-DSA-87 for signatures "in any use case". Anchor receipts are the one
;; place this platform signs something meant to be checked YEARS later, which
;; is exactly the exposure a future quantum adversary has: a classically signed
;; receipt could be forged after the fact. ANCHOR-11 kept the classical
;; signature beside this one for existing retainers; ANCHOR-16 removed it, so a
;; v3 receipt is signed with ML-DSA-87 alone and nothing here signs classically.
;;
;; WHERE THE KEY COMES FROM. A 32-byte seed (ML-DSA's xi), 64 hex characters in
;; `TMACH_ANCHOR_PQ_KEY`, from which OpenSSL derives the key pair
;; deterministically. It keeps the PQ name although it is now the only anchor
;; key, so a seed made for the retired classical key can never be read as an
;; ML-DSA one: the two variables never hold the same kind of thing.
;;
;; THE FFI. ML-DSA has no `EVP_PKEY_*` integer id, so the key is built by name
;; through `EVP_PKEY_fromdata` with a `seed` parameter. Two things crashed the
;; prototype and are written down where the next reader will look:
;;   - the OSSL_PARAM array, its key name and its data must be in NON-MOVING
;;     memory, because OpenSSL keeps the pointers while it reads them;
;;   - `EVP_PKEY_fromdata`'s out-pointer must START as NULL (`_ptr io`, not
;;     `_ptr o`): OpenSSL reads it first, and an uninitialised slot is a crash.
;; The constructors that return an OSSL_PARAM by value are not used; the struct
;; is filled by hand.
;;
;; Checked against the `openssl` command line in the same closure, which is a
;; separate implementation path (test/pq-signing-tests.rkt): the public key it
;; derives from the same seed, and its verification of our signature.

(require ffi/unsafe ffi/unsafe/define openssl/libcrypto racket/random racket/string
         (only-in "../../config.rkt" tmach-env))

(provide anchor-pq-seed anchor-pq-enabled? bytes->hex hex->bytes
         mldsa87-public-key mldsa87-sign mldsa87-verify? mldsa87-generate-seed
         MLDSA87-SEED-BYTES MLDSA87-PUBLIC-KEY-BYTES MLDSA87-SIGNATURE-BYTES
         MLDSA87-NAME)

(define MLDSA87-NAME "ML-DSA-87")
(define MLDSA87-SEED-BYTES 32)
(define MLDSA87-PUBLIC-KEY-BYTES 2592)   ; FIPS 204, ML-DSA-87
(define MLDSA87-SIGNATURE-BYTES 4627)

(define-ffi-definer defcrypto libcrypto #:default-make-fail make-not-available)

(define-cstruct _OSSL_PARAM
  ([key _pointer] [data_type _uint] [data _pointer] [data_size _size] [return_size _size]))
(define OSSL_PARAM_OCTET_STRING 5)
(define OSSL_PARAM_UNMODIFIED (sub1 (expt 2 64)))   ; (size_t)-1
(define EVP_PKEY_KEYPAIR #x87)

(defcrypto EVP_PKEY_CTX_new_from_name (_fun _pointer _string _pointer -> _pointer))
(defcrypto EVP_PKEY_CTX_free          (_fun _pointer -> _void))
(defcrypto EVP_PKEY_fromdata_init     (_fun _pointer -> _int))
(defcrypto EVP_PKEY_fromdata          (_fun _pointer (p : (_ptr io _pointer)) _int _pointer
                                            -> (rc : _int) -> (values rc p)))
(defcrypto EVP_PKEY_get_raw_public_key (_fun _pointer _bytes (len : (_ptr io _size))
                                             -> (rc : _int) -> (values rc len)))
(defcrypto EVP_PKEY_new_raw_public_key_ex (_fun _pointer _string _pointer _bytes _size -> _pointer))
(defcrypto EVP_PKEY_free              (_fun _pointer -> _void))
(defcrypto EVP_MD_CTX_new             (_fun -> _pointer))
(defcrypto EVP_MD_CTX_free            (_fun _pointer -> _void))
(defcrypto EVP_DigestSignInit         (_fun _pointer _pointer _pointer _pointer _pointer -> _int))
(defcrypto EVP_DigestSign             (_fun _pointer _bytes (len : (_ptr io _size)) _bytes _size
                                            -> (rc : _int) -> (values rc len)))
(defcrypto EVP_DigestVerifyInit       (_fun _pointer _pointer _pointer _pointer _pointer -> _int))
(defcrypto EVP_DigestVerify           (_fun _pointer _bytes _size _bytes _size -> _int))

(define (need-libcrypto!)
  (unless libcrypto
    (error 'pq-signing "libcrypto is unavailable; run under `nix develop` or the nix-built package")))

;; Hex both ways. Here since the classical signing module that used to own them
;; was removed (ANCHOR-16); the anchor code is their only other asker.
(define (bytes->hex bs)
  (apply string-append
         (for/list ([b (in-bytes bs)]) (if (< b 16) (format "0~x" b) (format "~x" b)))))

(define (hex->bytes s)
  (define t (string-trim s))
  (unless (even? (string-length t)) (error 'pq-signing "hex string has an odd length"))
  (list->bytes
   (for/list ([i (in-range 0 (string-length t) 2)])
     (or (string->number (substring t i (+ i 2)) 16)
         (error 'pq-signing "not a hex string")))))

(define (check-seed! seed)
  (unless (and (bytes? seed) (= MLDSA87-SEED-BYTES (bytes-length seed)))
    (error 'pq-signing "an ML-DSA seed is exactly ~a bytes" MLDSA87-SEED-BYTES)))

;; seed -> EVP_PKEY, handed to `proc` and freed afterwards. The seed's copy in
;; raw memory is zeroed before it is released: it is the private key.
(define (with-private seed proc)
  (need-libcrypto!)
  (check-seed! seed)
  (define kname (malloc 5 'raw))
  (define sbuf (malloc MLDSA87-SEED-BYTES 'raw))
  (define params (malloc (* 2 (ctype-sizeof _OSSL_PARAM)) 'raw))
  (define pctx #f)
  (define pkey #f)
  (dynamic-wind
    void
    (lambda ()
      (memcpy kname #"seed\0" 5)
      (memcpy sbuf seed MLDSA87-SEED-BYTES)
      (ptr-set! params _OSSL_PARAM 0
                (make-OSSL_PARAM kname OSSL_PARAM_OCTET_STRING sbuf MLDSA87-SEED-BYTES
                                 OSSL_PARAM_UNMODIFIED))
      (ptr-set! params _OSSL_PARAM 1 (make-OSSL_PARAM #f 0 #f 0 0))
      (set! pctx (EVP_PKEY_CTX_new_from_name #f MLDSA87-NAME #f))
      (unless pctx
        (error 'pq-signing "this libcrypto has no ~a (OpenSSL 3.5 or later is needed)" MLDSA87-NAME))
      (unless (= 1 (EVP_PKEY_fromdata_init pctx)) (error 'pq-signing "EVP_PKEY_fromdata_init failed"))
      (define-values (rc k) (EVP_PKEY_fromdata pctx #f EVP_PKEY_KEYPAIR params))
      (unless (and (= rc 1) k) (error 'pq-signing "could not build an ~a key from the seed" MLDSA87-NAME))
      (set! pkey k)
      (proc pkey))
    (lambda ()
      (when pkey (EVP_PKEY_free pkey))
      (when pctx (EVP_PKEY_CTX_free pctx))
      (memset sbuf 0 MLDSA87-SEED-BYTES)
      (free sbuf) (free kname) (free params))))

(define (with-md-ctx proc)
  (define ctx (EVP_MD_CTX_new))
  (unless ctx (error 'pq-signing "EVP_MD_CTX_new failed"))
  (dynamic-wind void (lambda () (proc ctx)) (lambda () (EVP_MD_CTX_free ctx))))

;; seed -> the 2,592-byte public key. Derived, never stored: a public key kept
;; beside the seed is a second copy that can disagree with it.
(define (mldsa87-public-key seed)
  (with-private seed
    (lambda (pkey)
      (define out (make-bytes MLDSA87-PUBLIC-KEY-BYTES))
      (define-values (rc len) (EVP_PKEY_get_raw_public_key pkey out MLDSA87-PUBLIC-KEY-BYTES))
      (unless (and (= rc 1) (= len MLDSA87-PUBLIC-KEY-BYTES))
        (error 'pq-signing "EVP_PKEY_get_raw_public_key failed"))
      out)))

;; Pure ML-DSA with an empty context string (FIPS 204's default), which is what
;; `openssl pkeyutl -sign -rawin` produces, so a retainer can check a receipt
;; with nothing but the openssl command line.
(define (mldsa87-sign seed msg)
  (with-private seed
    (lambda (pkey)
      (with-md-ctx
       (lambda (ctx)
         (unless (= 1 (EVP_DigestSignInit ctx #f #f #f pkey))
           (error 'pq-signing "EVP_DigestSignInit failed"))
         (define sig (make-bytes MLDSA87-SIGNATURE-BYTES))
         (define-values (rc len) (EVP_DigestSign ctx sig MLDSA87-SIGNATURE-BYTES msg (bytes-length msg)))
         (unless (and (= rc 1) (= len MLDSA87-SIGNATURE-BYTES))
           (error 'pq-signing "EVP_DigestSign failed"))
         sig)))))

;; Answers #f for anything malformed and never raises: it is asked about bytes
;; read from a retained file somebody else may have edited.
(define (mldsa87-verify? public-key msg sig)
  (cond
    [(not libcrypto) #f]
    [(not (and (bytes? public-key) (= MLDSA87-PUBLIC-KEY-BYTES (bytes-length public-key)))) #f]
    [(not (and (bytes? sig) (= MLDSA87-SIGNATURE-BYTES (bytes-length sig)))) #f]
    [else
     (with-handlers ([exn:fail? (lambda (_) #f)])
       (define pkey (EVP_PKEY_new_raw_public_key_ex #f MLDSA87-NAME #f public-key
                                                    MLDSA87-PUBLIC-KEY-BYTES))
       (and pkey
            (dynamic-wind
              void
              (lambda ()
                (with-md-ctx
                 (lambda (ctx)
                   (and (= 1 (EVP_DigestVerifyInit ctx #f #f #f pkey))
                        (= 1 (EVP_DigestVerify ctx sig MLDSA87-SIGNATURE-BYTES msg (bytes-length msg)))))))
              (lambda () (EVP_PKEY_free pkey)))))]))

(define (mldsa87-generate-seed) (crypto-random-bytes MLDSA87-SEED-BYTES))

;; `TMACH_ANCHOR_PQ_KEY`: 64 hex characters, or unset. Anything else is refused
;; rather than ignored — a typo must not quietly turn the second signature off.
(define (anchor-pq-seed)
  (define raw (tmach-env "ANCHOR_PQ_KEY"))
  (cond
    [(or (not raw) (string=? (string-trim raw) "")) #f]
    [(regexp-match? #px"^[0-9a-fA-F]{64}$" (string-trim raw)) (hex->bytes (string-trim raw))]
    [else (raise-user-error
           (string-append "TMACH_ANCHOR_PQ_KEY must be 64 hex characters (a 32-byte ML-DSA-87 seed). "
                          "It is NOT a passphrase: generate one with "
                          "`racket cli/telemachus-anchor.rkt keygen`."))]))

(define (anchor-pq-enabled?) (and (anchor-pq-seed) #t))
