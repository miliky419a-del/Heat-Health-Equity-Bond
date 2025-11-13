;; title: risk-oracle
;; version: 1.0.0
;; summary: Census + satellite + IAQ data for household heat risk scoring
;; description: This contract manages household heat risk assessment using multiple data sources

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-data (err u103))
(define-constant err-unauthorized (err u104))

;; Risk severity levels
(define-constant risk-low u1)
(define-constant risk-medium u2)
(define-constant risk-high u3)
(define-constant risk-critical u4)

;; Data source weights for risk calculation
(define-constant census-weight u30)
(define-constant satellite-weight u35)
(define-constant iaq-weight u35)

;; Data Variables
(define-data-var total-households uint u0)
(define-data-var oracle-operators (list 10 principal) (list))
(define-data-var assessment-fee uint u1000000) ;; 1 STX in microSTX

;; Data Maps

;; Household registry with baseline data
(define-map households
  { household-id: uint }
  {
    owner: principal,
    address-hash: (buff 32),
    census-score: uint,
    satellite-score: uint,
    iaq-score: uint,
    total-risk-score: uint,
    risk-level: uint,
    registered-at: uint,
    last-updated: uint,
    is-active: bool
  }
)

;; Historical risk assessments
(define-map risk-history
  { household-id: uint, timestamp: uint }
  {
    census-score: uint,
    satellite-score: uint,
    iaq-score: uint,
    total-risk-score: uint,
    risk-level: uint,
    assessed-by: principal
  }
)

;; Oracle operator permissions
(define-map authorized-oracles
  { operator: principal }
  { authorized: bool, added-at: uint }
)

;; Household data verification status
(define-map data-verification
  { household-id: uint, data-type: (string-ascii 20) }
  { verified: bool, verified-by: principal, verified-at: uint }
)

;; Public Functions

;; Register a new household
(define-public (register-household (address-hash (buff 32)))
  (let
    (
      (household-id (+ (var-get total-households) u1))
      (current-block stacks-block-height)
    )
    (asserts! (is-none (map-get? households { household-id: household-id })) err-already-exists)
    (map-set households
      { household-id: household-id }
      {
        owner: tx-sender,
        address-hash: address-hash,
        census-score: u0,
        satellite-score: u0,
        iaq-score: u0,
        total-risk-score: u0,
        risk-level: u0,
        registered-at: current-block,
        last-updated: current-block,
        is-active: true
      }
    )
    (var-set total-households household-id)
    (ok household-id)
  )
)

;; Update risk scores (oracle operators only)
(define-public (update-risk-scores 
    (household-id uint)
    (census-score uint)
    (satellite-score uint)
    (iaq-score uint)
  )
  (let
    (
      (household (unwrap! (map-get? households { household-id: household-id }) err-not-found))
      (total-score (calculate-total-risk census-score satellite-score iaq-score))
      (risk-level (calculate-risk-level total-score))
      (current-block stacks-block-height)
    )
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized)
    (asserts! (get is-active household) err-invalid-data)
    (asserts! (and (<= census-score u100) (<= satellite-score u100) (<= iaq-score u100)) err-invalid-data)
    
    ;; Update household record
    (map-set households
      { household-id: household-id }
      (merge household {
        census-score: census-score,
        satellite-score: satellite-score,
        iaq-score: iaq-score,
        total-risk-score: total-score,
        risk-level: risk-level,
        last-updated: current-block
      })
    )
    
    ;; Store in history
    (map-set risk-history
      { household-id: household-id, timestamp: current-block }
      {
        census-score: census-score,
        satellite-score: satellite-score,
        iaq-score: iaq-score,
        total-risk-score: total-score,
        risk-level: risk-level,
        assessed-by: tx-sender
      }
    )
    
    (ok true)
  )
)

;; Verify data source for household
(define-public (verify-data-source
    (household-id uint)
    (data-type (string-ascii 20))
  )
  (begin
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized)
    (asserts! (is-some (map-get? households { household-id: household-id })) err-not-found)
    (map-set data-verification
      { household-id: household-id, data-type: data-type }
      { verified: true, verified-by: tx-sender, verified-at: stacks-block-height }
    )
    (ok true)
  )
)

;; Add authorized oracle operator (owner only)
(define-public (add-oracle-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-oracles
      { operator: operator }
      { authorized: true, added-at: stacks-block-height }
    )
    (ok true)
  )
)

;; Remove oracle operator (owner only)
(define-public (remove-oracle-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-oracles
      { operator: operator }
      { authorized: false, added-at: stacks-block-height }
    )
    (ok true)
  )
)

;; Deactivate household
(define-public (deactivate-household (household-id uint))
  (let
    (
      (household (unwrap! (map-get? households { household-id: household-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner household)) err-unauthorized)
    (map-set households
      { household-id: household-id }
      (merge household { is-active: false })
    )
    (ok true)
  )
)

;; Read-only Functions

;; Get household information
(define-read-only (get-household (household-id uint))
  (map-get? households { household-id: household-id })
)

;; Get risk history
(define-read-only (get-risk-history (household-id uint) (timestamp uint))
  (map-get? risk-history { household-id: household-id, timestamp: timestamp })
)

;; Get total households count
(define-read-only (get-total-households)
  (ok (var-get total-households))
)

;; Check if oracle is authorized
(define-read-only (is-authorized-oracle (operator principal))
  (default-to false
    (get authorized (map-get? authorized-oracles { operator: operator }))
  )
)

;; Get data verification status
(define-read-only (get-verification-status
    (household-id uint)
    (data-type (string-ascii 20))
  )
  (map-get? data-verification { household-id: household-id, data-type: data-type })
)

;; Get assessment fee
(define-read-only (get-assessment-fee)
  (ok (var-get assessment-fee))
)

;; Private Functions

;; Calculate weighted total risk score
(define-private (calculate-total-risk
    (census-score uint)
    (satellite-score uint)
    (iaq-score uint)
  )
  (/ 
    (+ 
      (* census-score census-weight)
      (* satellite-score satellite-weight)
      (* iaq-score iaq-weight)
    )
    u100
  )
)

;; Determine risk level from total score
(define-private (calculate-risk-level (total-score uint))
  (if (<= total-score u25)
    risk-low
    (if (<= total-score u50)
      risk-medium
      (if (<= total-score u75)
        risk-high
        risk-critical
      )
    )
  )
)

