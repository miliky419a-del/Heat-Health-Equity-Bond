;; title: impact-payout
;; version: 1.0.0
;; summary: Payouts per reduction in degree-hours above safe thresholds
;; description: This contract manages outcome-based payments for heat risk reduction

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-not-found (err u301))
(define-constant err-already-paid (err u302))
(define-constant err-invalid-data (err u303))
(define-constant err-unauthorized (err u304))
(define-constant err-insufficient-funds (err u305))
(define-constant err-no-reduction (err u306))
(define-constant err-transfer-failed (err u307))

;; Temperature thresholds (in Fahrenheit * 10 for precision)
(define-constant safe-temp-threshold u780) ;; 78.0F
(define-constant high-temp-threshold u850) ;; 85.0F
(define-constant critical-temp-threshold u950) ;; 95.0F

;; Payout rates per degree-hour reduction (in microSTX)
(define-constant base-payout-rate u1000000) ;; 1 STX per degree-hour
(define-constant high-impact-multiplier u2) ;; 2x for high impact
(define-constant critical-impact-multiplier u3) ;; 3x for critical impact

;; Minimum reduction required for payout
(define-constant min-reduction-threshold u10) ;; 10 degree-hours

;; Data Variables
(define-data-var total-payouts uint u0)
(define-data-var total-amount-paid uint u0)
(define-data-var contract-balance uint u0)
(define-data-var payout-pool uint u0)
(define-data-var max-payout-per-claim uint u500000000) ;; 500 STX maximum

;; Data Maps

;; Payout claims
(define-map payout-claims
  { claim-id: uint }
  {
    intervention-id: uint,
    household-id: uint,
    beneficiary: principal,
    baseline-degree-hours: uint,
    post-intervention-degree-hours: uint,
    degree-hour-reduction: uint,
    payout-amount: uint,
    impact-tier: uint,
    claimed-at: uint,
    paid-at: uint,
    is-paid: bool
  }
)

;; Household payout history
(define-map household-payouts
  { household-id: uint }
  { 
    total-claims: uint,
    total-paid: uint,
    total-degree-hour-reduction: uint,
    last-claim-at: uint
  }
)

;; Beneficiary payout history
(define-map beneficiary-payouts
  { beneficiary: principal }
  {
    total-claims: uint,
    total-received: uint,
    interventions-count: uint
  }
)

;; Authorized payout assessors
(define-map authorized-assessors
  { assessor: principal }
  { authorized: bool, claims-processed: uint }
)

;; Temperature measurement records
(define-map temperature-records
  { household-id: uint, measurement-period: uint }
  {
    avg-temperature: uint,
    peak-temperature: uint,
    degree-hours-above-safe: uint,
    recorded-by: principal,
    recorded-at: uint
  }
)

;; Public Functions

;; Submit payout claim
(define-public (submit-claim
    (intervention-id uint)
    (household-id uint)
    (beneficiary principal)
    (baseline-degree-hours uint)
    (post-degree-hours uint)
  )
  (let
    (
      (claim-id (+ (var-get total-payouts) u1))
      (reduction (if (> baseline-degree-hours post-degree-hours)
                    (- baseline-degree-hours post-degree-hours)
                    u0))
      (impact-tier (calculate-impact-tier reduction))
      (payout-amount (calculate-payout reduction impact-tier))
    )
    (asserts! (is-authorized-assessor tx-sender) err-unauthorized)
    (asserts! (>= reduction min-reduction-threshold) err-no-reduction)
    (asserts! (<= payout-amount (var-get max-payout-per-claim)) err-invalid-data)
    
    ;; Create claim record
    (map-set payout-claims
      { claim-id: claim-id }
      {
        intervention-id: intervention-id,
        household-id: household-id,
        beneficiary: beneficiary,
        baseline-degree-hours: baseline-degree-hours,
        post-intervention-degree-hours: post-degree-hours,
        degree-hour-reduction: reduction,
        payout-amount: payout-amount,
        impact-tier: impact-tier,
        claimed-at: stacks-block-height,
        paid-at: u0,
        is-paid: false
      }
    )
    
    ;; Note: Household history will be updated when payout is processed
    
    (var-set total-payouts claim-id)
    (ok claim-id)
  )
)

;; Process payout (owner only)
(define-public (process-payout (claim-id uint))
  (let
    (
      (claim (unwrap! (map-get? payout-claims { claim-id: claim-id }) err-not-found))
      (payout-amount (get payout-amount claim))
      (beneficiary (get beneficiary claim))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (get is-paid claim)) err-already-paid)
    (asserts! (>= (var-get payout-pool) payout-amount) err-insufficient-funds)
    
    ;; Transfer funds to beneficiary
    (unwrap! (stx-transfer? payout-amount (as-contract tx-sender) beneficiary) err-transfer-failed)
    
    ;; Update claim status
    (map-set payout-claims
      { claim-id: claim-id }
      (merge claim {
        is-paid: true,
        paid-at: stacks-block-height
      })
    )
    
    ;; Update household payout history
    (unwrap-panic (update-household-payout-history (get household-id claim) payout-amount u0))
    
    ;; Update beneficiary history
    (unwrap-panic (update-beneficiary-history beneficiary payout-amount))
    
    ;; Update contract totals
    (var-set total-amount-paid (+ (var-get total-amount-paid) payout-amount))
    (var-set payout-pool (- (var-get payout-pool) payout-amount))
    
    (ok true)
  )
)

;; Record temperature measurement
(define-public (record-temperature
    (household-id uint)
    (measurement-period uint)
    (avg-temp uint)
    (peak-temp uint)
    (degree-hours uint)
  )
  (begin
    (asserts! (is-authorized-assessor tx-sender) err-unauthorized)
    (map-set temperature-records
      { household-id: household-id, measurement-period: measurement-period }
      {
        avg-temperature: avg-temp,
        peak-temperature: peak-temp,
        degree-hours-above-safe: degree-hours,
        recorded-by: tx-sender,
        recorded-at: stacks-block-height
      }
    )
    (ok true)
  )
)

;; Fund payout pool
(define-public (fund-pool (amount uint))
  (begin
    (unwrap! (stx-transfer? amount tx-sender (as-contract tx-sender)) err-transfer-failed)
    (var-set payout-pool (+ (var-get payout-pool) amount))
    (var-set contract-balance (+ (var-get contract-balance) amount))
    (ok true)
  )
)

;; Add authorized assessor (owner only)
(define-public (add-assessor (assessor principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-assessors
      { assessor: assessor }
      { authorized: true, claims-processed: u0 }
    )
    (ok true)
  )
)

;; Remove assessor (owner only)
(define-public (remove-assessor (assessor principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-assessors
      { assessor: assessor }
      { authorized: false, claims-processed: u0 }
    )
    (ok true)
  )
)

;; Update max payout per claim (owner only)
(define-public (update-max-payout (new-max uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set max-payout-per-claim new-max)
    (ok true)
  )
)

;; Withdraw excess funds (owner only)
(define-public (withdraw-excess (amount uint) (recipient principal))
  (let
    (
      (available (- (var-get contract-balance) (var-get payout-pool)))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= amount available) err-insufficient-funds)
    (unwrap! (as-contract (stx-transfer? amount tx-sender recipient)) err-transfer-failed)
    (var-set contract-balance (- (var-get contract-balance) amount))
    (ok true)
  )
)

;; Read-only Functions

;; Get claim details
(define-read-only (get-claim (claim-id uint))
  (map-get? payout-claims { claim-id: claim-id })
)

;; Get household payout history
(define-read-only (get-household-payouts (household-id uint))
  (map-get? household-payouts { household-id: household-id })
)

;; Get beneficiary payout history
(define-read-only (get-beneficiary-payouts (beneficiary principal))
  (map-get? beneficiary-payouts { beneficiary: beneficiary })
)

;; Get temperature record
(define-read-only (get-temperature-record (household-id uint) (period uint))
  (map-get? temperature-records { household-id: household-id, measurement-period: period })
)

;; Get total payouts
(define-read-only (get-total-payouts)
  (ok (var-get total-payouts))
)

;; Get total amount paid
(define-read-only (get-total-amount-paid)
  (ok (var-get total-amount-paid))
)

;; Get payout pool balance
(define-read-only (get-payout-pool-balance)
  (ok (var-get payout-pool))
)

;; Get contract balance
(define-read-only (get-contract-balance)
  (ok (var-get contract-balance))
)

;; Check if assessor is authorized
(define-read-only (is-authorized-assessor (assessor principal))
  (default-to false
    (get authorized (map-get? authorized-assessors { assessor: assessor }))
  )
)

;; Calculate payout for a given reduction
(define-read-only (estimate-payout (reduction uint) (tier uint))
  (ok (calculate-payout reduction tier))
)

;; Private Functions

;; Calculate impact tier based on reduction
(define-private (calculate-impact-tier (reduction uint))
  (if (<= reduction u50)
    u1  ;; Low impact
    (if (<= reduction u100)
      u2  ;; Medium impact
      (if (<= reduction u200)
        u3  ;; High impact
        u4  ;; Critical impact
      )
    )
  )
)

;; Calculate payout amount
(define-private (calculate-payout (reduction uint) (impact-tier uint))
  (let
    (
      (base-amount (* reduction base-payout-rate))
      (multiplier (if (is-eq impact-tier u4)
                    critical-impact-multiplier
                    (if (is-eq impact-tier u3)
                      high-impact-multiplier
                      u1
                    )
                  ))
    )
    (* base-amount multiplier)
  )
)

;; Update household payout history
(define-public (update-household-payout-history (household-id uint) (amount-paid uint) (reduction uint))
  (let
    (
      (current (default-to
        { total-claims: u0, total-paid: u0, total-degree-hour-reduction: u0, last-claim-at: u0 }
        (map-get? household-payouts { household-id: household-id })
      ))
    )
    (begin
      (map-set household-payouts
        { household-id: household-id }
        {
          total-claims: (if (> amount-paid u0) (get total-claims current) (+ (get total-claims current) u1)),
          total-paid: (+ (get total-paid current) amount-paid),
          total-degree-hour-reduction: (+ (get total-degree-hour-reduction current) reduction),
          last-claim-at: stacks-block-height
        }
      )
      (ok true)
    )
  )
)

;; Update beneficiary payout history
(define-public (update-beneficiary-history (beneficiary principal) (amount uint))
  (let
    (
      (current (default-to
        { total-claims: u0, total-received: u0, interventions-count: u0 }
        (map-get? beneficiary-payouts { beneficiary: beneficiary })
      ))
    )
    (begin
      (map-set beneficiary-payouts
        { beneficiary: beneficiary }
        {
          total-claims: (+ (get total-claims current) u1),
          total-received: (+ (get total-received current) amount),
          interventions-count: (+ (get interventions-count current) u1)
        }
      )
      (ok true)
    )
  )
)

