;; Investigation Workflow Coordinator Smart Contract
;; Manages fraud investigation workflows, evidence tracking, and case coordination

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-invalid (err u102))
(define-constant err-unauthorized (err u103))

;; Data Variables
(define-data-var case-id-nonce uint u0)
(define-data-var evidence-id-nonce uint u0)
(define-data-var investigator-id-nonce uint u0)
(define-data-var total-cases uint u0)

;; Data Maps

;; Investigation Cases
(define-map investigation-cases
  { case-id: uint }
  {
    claim-id: uint,
    case-type: (string-ascii 32),
    priority: uint,                    ;; 1-5 scale
    status: (string-ascii 32),         ;; "open", "investigating", "closed", "escalated"
    assigned-investigator: uint,
    created-by: principal,
    created-at: uint,
    updated-at: uint,
    estimated-completion: uint,
    actual-completion: uint,
    fraud-confirmed: bool,
    recovery-amount: uint,
    case-notes: (string-ascii 256)
  }
)

;; Investigation Evidence
(define-map evidence-items
  { evidence-id: uint }
  {
    case-id: uint,
    evidence-type: (string-ascii 32),  ;; "document", "photo", "witness", "expert"
    description: (string-ascii 128),
    hash: (string-ascii 64),           ;; content hash for verification
    submitted-by: principal,
    chain-of-custody: (list 10 { handler: principal, timestamp: uint, action: (string-ascii 32) }),
    verified: bool,
    relevance-score: uint,
    created-at: uint
  }
)

;; Investigators Registry
(define-map investigators
  { investigator-id: uint }
  {
    name: (string-ascii 64),
    license-number: (string-ascii 32),
    specialization: (string-ascii 32),
    experience-years: uint,
    active-cases: uint,
    completed-cases: uint,
    success-rate: uint,
    avg-case-duration: uint,
    certification-level: uint,
    status: (string-ascii 32)
  }
)

;; Case Activities and Timeline
(define-map case-activities
  { case-id: uint, activity-id: uint }
  {
    activity-type: (string-ascii 32),
    description: (string-ascii 128),
    performed-by: principal,
    timestamp: uint,
    duration-minutes: uint,
    outcome: (string-ascii 64)
  }
)

;; Investigation Reports
(define-map investigation-reports
  { case-id: uint }
  {
    investigator-id: uint,
    findings: (string-ascii 512),
    recommendations: (string-ascii 256),
    evidence-summary: (string-ascii 256),
    fraud-indicators: (list 10 (string-ascii 32)),
    confidence-level: uint,
    financial-impact: uint,
    recovery-potential: uint,
    submitted-at: uint,
    approved: bool
  }
)

;; Case Collaboration
(define-map case-collaborators
  { case-id: uint, collaborator: principal }
  {
    role: (string-ascii 32),           ;; "investigator", "adjuster", "expert", "legal"
    permissions: (list 5 (string-ascii 16)),
    added-at: uint,
    added-by: principal
  }
)

;; Helper Functions

;; Generate next case ID
(define-private (get-next-case-id)
  (let ((current-id (var-get case-id-nonce)))
    (var-set case-id-nonce (+ current-id u1))
    current-id
  )
)

;; Generate next evidence ID
(define-private (get-next-evidence-id)
  (let ((current-id (var-get evidence-id-nonce)))
    (var-set evidence-id-nonce (+ current-id u1))
    current-id
  )
)

;; Generate next investigator ID
(define-private (get-next-investigator-id)
  (let ((current-id (var-get investigator-id-nonce)))
    (var-set investigator-id-nonce (+ current-id u1))
    current-id
  )
)

;; Calculate case priority based on claim amount and risk score
(define-private (calculate-priority (claim-amount uint) (risk-score uint))
  (let (
    (amount-factor (if (> claim-amount u100000) u2 u1))
    (risk-factor (if (> risk-score u80) u2 (if (> risk-score u60) u1 u0)))
    (base-priority (+ amount-factor risk-factor))
  )
    (if (> base-priority u5) u5 (if (< base-priority u1) u1 base-priority))
  )
)

;; Update investigator workload
(define-private (update-investigator-workload (investigator-id uint) (increment bool))
  (match (map-get? investigators { investigator-id: investigator-id })
    investigator
    (let (
      (current-cases (get active-cases investigator))
      (new-cases (if increment 
                    (+ current-cases u1) 
                    (if (> current-cases u0) (- current-cases u1) u0)))
    )
      (map-set investigators
        { investigator-id: investigator-id }
        (merge investigator { active-cases: new-cases })
      )
      true
    )
    false
  )
)

;; Add activity to case timeline
(define-private (add-case-activity 
  (case-id uint)
  (activity-type (string-ascii 32))
  (description (string-ascii 128))
  (duration uint)
)
  (let ((activity-count (default-to u0 (get-case-activity-count case-id))))
    (map-set case-activities
      { case-id: case-id, activity-id: activity-count }
      {
        activity-type: activity-type,
        description: description,
        performed-by: tx-sender,
        timestamp: block-height,
        duration-minutes: duration,
        outcome: ""
      }
    )
    true
  )
)

;; Get case activity count (simplified - would track separately in production)
(define-private (get-case-activity-count (case-id uint))
  (some u0)  ;; Simplified for this implementation
)

;; Public Functions

;; Register new investigator
(define-public (register-investigator
  (name (string-ascii 64))
  (license-number (string-ascii 32))
  (specialization (string-ascii 32))
  (experience-years uint)
  (certification-level uint)
)
  (let ((investigator-id (get-next-investigator-id)))
    (map-set investigators
      { investigator-id: investigator-id }
      {
        name: name,
        license-number: license-number,
        specialization: specialization,
        experience-years: experience-years,
        active-cases: u0,
        completed-cases: u0,
        success-rate: u0,
        avg-case-duration: u0,
        certification-level: certification-level,
        status: "active"
      }
    )
    (ok investigator-id)
  )
)

;; Create new investigation case
(define-public (create-investigation-case
  (claim-id uint)
  (case-type (string-ascii 32))
  (claim-amount uint)
  (risk-score uint)
  (assigned-investigator uint)
)
  (let (
    (case-id (get-next-case-id))
    (priority (calculate-priority claim-amount risk-score))
    (estimated-days (if (> priority u3) u14 u21))
  )
    (map-set investigation-cases
      { case-id: case-id }
      {
        claim-id: claim-id,
        case-type: case-type,
        priority: priority,
        status: "open",
        assigned-investigator: assigned-investigator,
        created-by: tx-sender,
        created-at: block-height,
        updated-at: block-height,
        estimated-completion: (+ block-height (* estimated-days u144)), ;; blocks per day
        actual-completion: u0,
        fraud-confirmed: false,
        recovery-amount: u0,
        case-notes: ""
      }
    )
    (var-set total-cases (+ (var-get total-cases) u1))
    (update-investigator-workload assigned-investigator true)
    (add-case-activity case-id "created" "Investigation case created" u0)
    (ok case-id)
  )
)

;; Submit evidence for a case
(define-public (submit-evidence
  (case-id uint)
  (evidence-type (string-ascii 32))
  (description (string-ascii 128))
  (content-hash (string-ascii 64))
  (relevance-score uint)
)
  (let ((evidence-id (get-next-evidence-id)))
    (map-set evidence-items
      { evidence-id: evidence-id }
      {
        case-id: case-id,
        evidence-type: evidence-type,
        description: description,
        hash: content-hash,
        submitted-by: tx-sender,
        chain-of-custody: (list { handler: tx-sender, timestamp: block-height, action: "submitted" }),
        verified: false,
        relevance-score: relevance-score,
        created-at: block-height
      }
    )
    (add-case-activity case-id "evidence-submitted" description u15)
    (ok evidence-id)
  )
)

;; Update case status
(define-public (update-case-status
  (case-id uint)
  (new-status (string-ascii 32))
  (notes (string-ascii 256))
)
  (match (map-get? investigation-cases { case-id: case-id })
    case-data
    (begin
      (map-set investigation-cases
        { case-id: case-id }
        (merge case-data {
          status: new-status,
          updated-at: block-height,
          case-notes: notes,
          actual-completion: (if (or (is-eq new-status "closed") (is-eq new-status "resolved")) 
                               block-height 
                               (get actual-completion case-data))
        })
      )
      ;; Update investigator workload if case is closed
      (if (or (is-eq new-status "closed") (is-eq new-status "resolved"))
        (update-investigator-workload (get assigned-investigator case-data) false)
        true
      )
      (add-case-activity case-id "status-updated" "Status updated" u5)
      (ok true)
    )
    err-not-found
  )
)

;; Submit investigation report
(define-public (submit-investigation-report
  (case-id uint)
  (findings (string-ascii 512))
  (recommendations (string-ascii 256))
  (evidence-summary (string-ascii 256))
  (fraud-indicators (list 10 (string-ascii 32)))
  (confidence-level uint)
  (financial-impact uint)
  (recovery-potential uint)
)
  (match (map-get? investigation-cases { case-id: case-id })
    case-data
    (begin
      (map-set investigation-reports
        { case-id: case-id }
        {
          investigator-id: (get assigned-investigator case-data),
          findings: findings,
          recommendations: recommendations,
          evidence-summary: evidence-summary,
          fraud-indicators: fraud-indicators,
          confidence-level: confidence-level,
          financial-impact: financial-impact,
          recovery-potential: recovery-potential,
          submitted-at: block-height,
          approved: false
        }
      )
      ;; Update case with fraud confirmation if confidence is high
      (if (> confidence-level u80)
        (map-set investigation-cases
          { case-id: case-id }
          (merge case-data {
            fraud-confirmed: true,
            recovery-amount: recovery-potential,
            status: "report-submitted"
          })
        )
        (map-set investigation-cases
          { case-id: case-id }
          (merge case-data { status: "report-submitted" })
        )
      )
      (add-case-activity case-id "report-submitted" "Investigation report submitted" u60)
      (ok true)
    )
    err-not-found
  )
)

;; Add collaborator to case
(define-public (add-case-collaborator
  (case-id uint)
  (collaborator principal)
  (role (string-ascii 32))
  (permissions (list 5 (string-ascii 16)))
)
  (begin
    (map-set case-collaborators
      { case-id: case-id, collaborator: collaborator }
      {
        role: role,
        permissions: permissions,
        added-at: block-height,
        added-by: tx-sender
      }
    )
    (add-case-activity case-id "collaborator-added" "New collaborator added to case" u5)
    (ok true)
  )
)

;; Verify evidence
(define-public (verify-evidence (evidence-id uint) (verified bool))
  (match (map-get? evidence-items { evidence-id: evidence-id })
    evidence
    (begin
      (map-set evidence-items
        { evidence-id: evidence-id }
        (merge evidence { verified: verified })
      )
      (ok true)
    )
    err-not-found
  )
)

;; Read-only Functions

;; Get investigation case
(define-read-only (get-investigation-case (case-id uint))
  (map-get? investigation-cases { case-id: case-id })
)

;; Get evidence item
(define-read-only (get-evidence-item (evidence-id uint))
  (map-get? evidence-items { evidence-id: evidence-id })
)

;; Get investigator
(define-read-only (get-investigator (investigator-id uint))
  (map-get? investigators { investigator-id: investigator-id })
)

;; Get investigation report
(define-read-only (get-investigation-report (case-id uint))
  (map-get? investigation-reports { case-id: case-id })
)

;; Get case collaborator
(define-read-only (get-case-collaborator (case-id uint) (collaborator principal))
  (map-get? case-collaborators { case-id: case-id, collaborator: collaborator })
)

;; Get system statistics
(define-read-only (get-system-stats)
  {
    total-cases: (var-get total-cases),
    total-investigators: (var-get investigator-id-nonce),
    total-evidence-items: (var-get evidence-id-nonce)
  }
)


;; title: investigation-workflow-coordinator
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

