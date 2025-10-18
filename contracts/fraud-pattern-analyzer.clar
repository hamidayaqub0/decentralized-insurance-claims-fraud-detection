;; Fraud Pattern Analyzer Smart Contract
;; Detects fraudulent insurance claims via pattern analysis, anomaly scoring, and network indicators

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-invalid (err u102))

;; Data Vars
(define-data-var claim-id-nonce uint u0)
(define-data-var actor-id-nonce uint u0)
(define-data-var total-claims uint u0)
(define-data-var total-flagged uint u0)

;; Maps
;; Registered actors (policy-holders, providers, adjusters)
(define-map actors
  { actor-id: uint }
  {
    kind: (string-ascii 16),           ;; "policy", "provider", "adjuster"
    name: (string-ascii 64),
    risk-score: uint,                  ;; rolling actor risk 0-100
    claims-involved: uint,
    network-degree: uint,              ;; number of directly linked co-actors
    created-at: uint,
    active: bool
  }
)

;; Relationships between actors (undirected edge counter by pair key ordering)
(define-map actor-links
  { small-id: uint, large-id: uint }
  { interactions: uint }
)

;; Stored claims
(define-map claims
  { claim-id: uint }
  {
    policy-id: (string-ascii 64),
    actor-policy: uint,                ;; actor-id for policy owner
    actor-provider: uint,              ;; actor-id for service provider
    amount: uint,                      ;; claim amount in minimal units
    incident-type: (string-ascii 32),  ;; e.g., "auto", "health", "property"
    incident-time: uint,
    location-code: (string-ascii 16),
    prior-claims-count: uint,
    time-since-policy-start: uint,
    simple-features: (list 10 uint),   ;; user-supplied numeric features (bounded, sanitized off-chain)
    anomaly-score: uint,               ;; computed 0-100
    risk-score: uint,                  ;; computed 0-100
    flagged: bool,
    created-at: uint
  }
)

;; Per-actor rolling stats
(define-map actor-stats
  { actor-id: uint }
  {
    total-claims: uint,
    total-amount: uint,
    avg-amount: uint,
    recent-anomaly-avg: uint,
    recent-risk-avg: uint
  }
)

;; Threshold configuration
(define-data-var base-flag-threshold uint u70)      ;; default risk threshold to flag
(define-data-var amount-risk-scale uint u5)         ;; per 10k units adds this much risk
(define-data-var recency-bonus uint u10)            ;; if incident is within short window
(define-data-var prior-claims-weight uint u3)
(define-data-var provider-network-weight uint u4)
(define-data-var feature-weight uint u2)

;; Helpers
(define-private (next-claim-id)
  (let ((n (var-get claim-id-nonce)))
    (var-set claim-id-nonce (+ n u1))
    n))

(define-private (next-actor-id)
  (let ((n (var-get actor-id-nonce)))
    (var-set actor-id-nonce (+ n u1))
    n))

;; canonical pair for link key
(define-private (canon-pair (a uint) (b uint))
  (if (<= a b)
    { small: a, large: b }
    { small: b, large: a }))

;; safe-div: returns 0 if denom is 0
(define-private (safe-div (num uint) (den uint))
  (if (> den u0) (/ num den) u0))

;; clamp 0..100
(define-private (clamp100 (x uint))
  (if (> x u100) u100 x))

;; simple anomaly estimator from feature list (bounded arithmetic only)
(define-private (compute-anomaly (features (list 10 uint)))
  (let ((sum (fold + features u0)))
    (clamp100 (safe-div sum u20))))

;; derive risk using interpretable heuristic
(define-private (compute-risk
  (amount uint)
  (prior-claims uint)
  (recent bool)
  (provider-degree uint)
  (anomaly uint)
)
  (let (
    (amount-k (/ amount u10000))
    (amount-risk (* amount-k (var-get amount-risk-scale)))
    (prior-risk (* prior-claims (var-get prior-claims-weight)))
    (recency (if recent (var-get recency-bonus) u0))
    (provider-risk (* provider-degree (var-get provider-network-weight)))
    (feature-risk (* anomaly (var-get feature-weight)))
    (raw (+ amount-risk (+ prior-risk (+ recency (+ provider-risk feature-risk)))))
  )
    (clamp100 raw)))

;; network update between two actors
(define-private (link-actors (a uint) (b uint))
  (let ((pair (canon-pair a b)))
    (let ((existing (default-to { interactions: u0 }
                     (map-get? actor-links { small-id: (get small pair), large-id: (get large pair) }))))
      (map-set actor-links { small-id: (get small pair), large-id: (get large pair) }
        { interactions: (+ (get interactions existing) u1) })
      true)))

;; update actor stats rolling
(define-private (update-actor-stats (actor-id uint) (amount uint) (anomaly uint) (risk uint))
  (let ((prev (default-to { total-claims: u0, total-amount: u0, avg-amount: u0, recent-anomaly-avg: u0, recent-risk-avg: u0 }
                (map-get? actor-stats { actor-id: actor-id }))))
    (let ((n (+ (get total-claims prev) u1))
          (tot (+ (get total-amount prev) amount))
          (avg (safe-div tot n))
          (an-avg (safe-div (+ (get recent-anomaly-avg prev) anomaly) u2))
          (rk-avg (safe-div (+ (get recent-risk-avg prev) risk) u2)))
      (map-set actor-stats { actor-id: actor-id }
        { total-claims: n,
          total-amount: tot,
          avg-amount: avg,
          recent-anomaly-avg: an-avg,
          recent-risk-avg: rk-avg })
      true)))

;; update actor core record
(define-private (touch-actor (actor-id uint) (risk uint))
  (match (map-get? actors { actor-id: actor-id })
    actor
    (let ((new-risk (clamp100 (safe-div (+ (* (get risk-score actor) u3) risk) u4))))
      (map-set actors { actor-id: actor-id }
        (merge actor {
          risk-score: new-risk,
          claims-involved: (+ (get claims-involved actor) u1)
        }))
      true)
    false))

;; Public API

(define-public (register-actor (kind (string-ascii 16)) (name (string-ascii 64)))
  (let ((id (next-actor-id)))
    (map-set actors { actor-id: id }
      { kind: kind,
        name: name,
        risk-score: u0,
        claims-involved: u0,
        network-degree: u0,
        created-at: block-height,
        active: true })
    (ok id)))

(define-public (record-relationship (a uint) (b uint))
  (begin
    (link-actors a b)
    ;; bump each actor's degree (approximate by +1 on new interaction)
    (match (map-get? actors { actor-id: a })
      arec
      (map-set actors { actor-id: a } (merge arec { network-degree: (+ (get network-degree arec) u1) }))
      false)
    (match (map-get? actors { actor-id: b })
      brec
      (map-set actors { actor-id: b } (merge brec { network-degree: (+ (get network-degree brec) u1) }))
      false)
    (ok true)))

(define-public (submit-claim
  (policy-id (string-ascii 64))
  (actor-policy uint)
  (actor-provider uint)
  (amount uint)
  (incident-type (string-ascii 32))
  (incident-time uint)
  (location-code (string-ascii 16))
  (prior-claims-count uint)
  (time-since-policy-start uint)
  (features (list 10 uint))
)
  (let ((cid (next-claim-id)))
    (let ((provider-degree (match (map-get? actors { actor-id: actor-provider })
                               provider-data (get network-degree provider-data)
                               u0)))
      (let ((anomaly (compute-anomaly features))
            (recent (if (< time-since-policy-start u30) true false))
            (risk (compute-risk amount prior-claims-count recent provider-degree anomaly)))
        (let ((flag (if (>= risk (var-get base-flag-threshold)) true false)))
          (map-set claims { claim-id: cid }
            { policy-id: policy-id,
              actor-policy: actor-policy,
              actor-provider: actor-provider,
              amount: amount,
              incident-type: incident-type,
              incident-time: incident-time,
              location-code: location-code,
              prior-claims-count: prior-claims-count,
              time-since-policy-start: time-since-policy-start,
              simple-features: features,
              anomaly-score: anomaly,
              risk-score: risk,
              flagged: flag,
              created-at: block-height })
          ;; statistics
          (var-set total-claims (+ (var-get total-claims) u1))
          (if flag (var-set total-flagged (+ (var-get total-flagged) u1)) true)
          (update-actor-stats actor-policy amount anomaly risk)
          (update-actor-stats actor-provider amount anomaly risk)
          (touch-actor actor-policy risk)
          (touch-actor actor-provider risk)
          (link-actors actor-policy actor-provider)
          (ok cid))))))

(define-public (set-thresholds
  (base uint)
  (amount-scale uint)
  (recency uint)
  (prior uint)
  (provider uint)
  (feature uint)
)
  (begin
    (var-set base-flag-threshold base)
    (var-set amount-risk-scale amount-scale)
    (var-set recency-bonus recency)
    (var-set prior-claims-weight prior)
    (var-set provider-network-weight provider)
    (var-set feature-weight feature)
    (ok true)))

;; Read-only
(define-read-only (get-actor (actor-id uint)) (map-get? actors { actor-id: actor-id }))
(define-read-only (get-claim (claim-id uint)) (map-get? claims { claim-id: claim-id }))

(define-read-only (get-link (a uint) (b uint))
  (let ((p (canon-pair a b)))
    (map-get? actor-links { small-id: (get small p), large-id: (get large p) })))

(define-read-only (get-actor-stats (actor-id uint))
  (map-get? actor-stats { actor-id: actor-id }))

(define-read-only (stats)
  { total-actors: (var-get actor-id-nonce),
    total-claims: (var-get total-claims),
    total-flagged: (var-get total-flagged),
    flag-rate: (safe-div (* (var-get total-flagged) u100) (if (> (var-get total-claims) u0) (var-get total-claims) u1)) })


;; title: fraud-pattern-analyzer
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

