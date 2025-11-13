;; title: intervention-tracker
;; version: 1.0.0
;; summary: Track shade, albedo, ventilation, and electrification upgrades
;; description: This contract tracks heat reduction interventions for vulnerable households

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-already-exists (err u202))
(define-constant err-invalid-data (err u203))
(define-constant err-unauthorized (err u204))
(define-constant err-invalid-status (err u205))

;; Intervention types
(define-constant intervention-shade u1)
(define-constant intervention-albedo u2)
(define-constant intervention-ventilation u3)
(define-constant intervention-electrification u4)

;; Intervention status
(define-constant status-proposed u1)
(define-constant status-approved u2)
(define-constant status-in-progress u3)
(define-constant status-completed u4)
(define-constant status-verified u5)
(define-constant status-rejected u6)

;; Data Variables
(define-data-var total-interventions uint u0)
(define-data-var total-verified-interventions uint u0)
(define-data-var minimum-cost uint u100000000) ;; 100 STX minimum
(define-data-var maximum-cost uint u10000000000) ;; 10,000 STX maximum

;; Data Maps

;; Intervention registry
(define-map interventions
  { intervention-id: uint }
  {
    household-id: uint,
    intervention-type: uint,
    implementer: principal,
    cost: uint,
    description: (string-ascii 256),
    status: uint,
    proposed-at: uint,
    started-at: uint,
    completed-at: uint,
    verified-at: uint,
    verified-by: principal
  }
)

;; Household interventions mapping
(define-map household-interventions
  { household-id: uint }
  { intervention-ids: (list 50 uint), intervention-count: uint }
)

;; Implementer permissions
(define-map authorized-implementers
  { implementer: principal }
  { authorized: bool, interventions-completed: uint, added-at: uint }
)

;; Verifier permissions
(define-map authorized-verifiers
  { verifier: principal }
  { authorized: bool, verifications-completed: uint, added-at: uint }
)

;; Intervention impact metrics
(define-map intervention-metrics
  { intervention-id: uint }
  {
    expected-degree-hour-reduction: uint,
    actual-degree-hour-reduction: uint,
    efficiency-rating: uint,
    measured-at: uint
  }
)

;; Public Functions

;; Propose a new intervention
(define-public (propose-intervention
    (household-id uint)
    (intervention-type uint)
    (cost uint)
    (description (string-ascii 256))
  )
  (let
    (
      (intervention-id (+ (var-get total-interventions) u1))
      (current-block stacks-block-height)
      (zero-principal 'SP000000000000000000002Q6VF78)
    )
    (asserts! (is-authorized-implementer tx-sender) err-unauthorized)
    (asserts! (and (>= intervention-type u1) (<= intervention-type u4)) err-invalid-data)
    (asserts! (and (>= cost (var-get minimum-cost)) (<= cost (var-get maximum-cost))) err-invalid-data)
    
    (map-set interventions
      { intervention-id: intervention-id }
      {
        household-id: household-id,
        intervention-type: intervention-type,
        implementer: tx-sender,
        cost: cost,
        description: description,
        status: status-proposed,
        proposed-at: current-block,
        started-at: u0,
        completed-at: u0,
        verified-at: u0,
        verified-by: zero-principal
      }
    )
    
    ;; Add to household interventions list
    (try! (add-intervention-to-household household-id intervention-id))
    
    (var-set total-interventions intervention-id)
    (ok intervention-id)
  )
)

;; Approve intervention (owner only)
(define-public (approve-intervention (intervention-id uint))
  (let
    (
      (intervention (unwrap! (map-get? interventions { intervention-id: intervention-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status intervention) status-proposed) err-invalid-status)
    
    (map-set interventions
      { intervention-id: intervention-id }
      (merge intervention { status: status-approved })
    )
    (ok true)
  )
)

;; Start intervention implementation
(define-public (start-intervention (intervention-id uint))
  (let
    (
      (intervention (unwrap! (map-get? interventions { intervention-id: intervention-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get implementer intervention)) err-unauthorized)
    (asserts! (is-eq (get status intervention) status-approved) err-invalid-status)
    
    (map-set interventions
      { intervention-id: intervention-id }
      (merge intervention { 
        status: status-in-progress,
        started-at: stacks-block-height
      })
    )
    (ok true)
  )
)

;; Complete intervention implementation
(define-public (complete-intervention (intervention-id uint))
  (let
    (
      (intervention (unwrap! (map-get? interventions { intervention-id: intervention-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get implementer intervention)) err-unauthorized)
    (asserts! (is-eq (get status intervention) status-in-progress) err-invalid-status)
    
    (map-set interventions
      { intervention-id: intervention-id }
      (merge intervention { 
        status: status-completed,
        completed-at: stacks-block-height
      })
    )
    (ok true)
  )
)

;; Verify intervention (verifiers only)
(define-public (verify-intervention
    (intervention-id uint)
    (expected-reduction uint)
  )
  (let
    (
      (intervention (unwrap! (map-get? interventions { intervention-id: intervention-id }) err-not-found))
      (verifier-data (unwrap! (map-get? authorized-verifiers { verifier: tx-sender }) err-unauthorized))
    )
    (asserts! (get authorized verifier-data) err-unauthorized)
    (asserts! (is-eq (get status intervention) status-completed) err-invalid-status)
    
    ;; Update intervention status
    (map-set interventions
      { intervention-id: intervention-id }
      (merge intervention { 
        status: status-verified,
        verified-at: stacks-block-height,
        verified-by: tx-sender
      })
    )
    
    ;; Record expected impact
    (map-set intervention-metrics
      { intervention-id: intervention-id }
      {
        expected-degree-hour-reduction: expected-reduction,
        actual-degree-hour-reduction: u0,
        efficiency-rating: u0,
        measured-at: u0
      }
    )
    
    ;; Update verifier stats
    (map-set authorized-verifiers
      { verifier: tx-sender }
      (merge verifier-data { verifications-completed: (+ (get verifications-completed verifier-data) u1) })
    )
    
    (var-set total-verified-interventions (+ (var-get total-verified-interventions) u1))
    (ok true)
  )
)

;; Record actual impact metrics
(define-public (record-impact-metrics
    (intervention-id uint)
    (actual-reduction uint)
  )
  (let
    (
      (intervention (unwrap! (map-get? interventions { intervention-id: intervention-id }) err-not-found))
      (metrics (unwrap! (map-get? intervention-metrics { intervention-id: intervention-id }) err-not-found))
      (expected (get expected-degree-hour-reduction metrics))
      (efficiency (if (> expected u0) (/ (* actual-reduction u100) expected) u0))
    )
    (asserts! (is-authorized-verifier tx-sender) err-unauthorized)
    (asserts! (is-eq (get status intervention) status-verified) err-invalid-status)
    
    (map-set intervention-metrics
      { intervention-id: intervention-id }
      (merge metrics {
        actual-degree-hour-reduction: actual-reduction,
        efficiency-rating: efficiency,
        measured-at: stacks-block-height
      })
    )
    (ok true)
  )
)

;; Add authorized implementer (owner only)
(define-public (add-implementer (implementer principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-implementers
      { implementer: implementer }
      { authorized: true, interventions-completed: u0, added-at: stacks-block-height }
    )
    (ok true)
  )
)

;; Add authorized verifier (owner only)
(define-public (add-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-verifiers
      { verifier: verifier }
      { authorized: true, verifications-completed: u0, added-at: stacks-block-height }
    )
    (ok true)
  )
)

;; Reject intervention (owner only)
(define-public (reject-intervention (intervention-id uint))
  (let
    (
      (intervention (unwrap! (map-get? interventions { intervention-id: intervention-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status intervention) status-proposed) err-invalid-status)
    
    (map-set interventions
      { intervention-id: intervention-id }
      (merge intervention { status: status-rejected })
    )
    (ok true)
  )
)

;; Read-only Functions

;; Get intervention details
(define-read-only (get-intervention (intervention-id uint))
  (map-get? interventions { intervention-id: intervention-id })
)

;; Get household interventions
(define-read-only (get-household-interventions (household-id uint))
  (map-get? household-interventions { household-id: household-id })
)

;; Get intervention metrics
(define-read-only (get-intervention-metrics (intervention-id uint))
  (map-get? intervention-metrics { intervention-id: intervention-id })
)

;; Get total interventions
(define-read-only (get-total-interventions)
  (ok (var-get total-interventions))
)

;; Get total verified interventions
(define-read-only (get-total-verified-interventions)
  (ok (var-get total-verified-interventions))
)

;; Check if implementer is authorized
(define-read-only (is-authorized-implementer (implementer principal))
  (default-to false
    (get authorized (map-get? authorized-implementers { implementer: implementer }))
  )
)

;; Check if verifier is authorized
(define-read-only (is-authorized-verifier (verifier principal))
  (default-to false
    (get authorized (map-get? authorized-verifiers { verifier: verifier }))
  )
)

;; Get implementer stats
(define-read-only (get-implementer-stats (implementer principal))
  (map-get? authorized-implementers { implementer: implementer })
)

;; Get verifier stats
(define-read-only (get-verifier-stats (verifier principal))
  (map-get? authorized-verifiers { verifier: verifier })
)

;; Private Functions

;; Add intervention to household's list
(define-private (add-intervention-to-household (household-id uint) (intervention-id uint))
  (let
    (
      (current-data (default-to 
        { intervention-ids: (list), intervention-count: u0 }
        (map-get? household-interventions { household-id: household-id })
      ))
      (current-list (get intervention-ids current-data))
      (new-list (unwrap! (as-max-len? (append current-list intervention-id) u50) err-invalid-data))
    )
    (map-set household-interventions
      { household-id: household-id }
      { 
        intervention-ids: new-list,
        intervention-count: (+ (get intervention-count current-data) u1)
      }
    )
    (ok true)
  )
)

