;; title: performance-payout
;; version: 1.0.0
;; summary: $/MMBtu saved; bonuses for peak hour delta-T widening
;; description: Manages outcome-based payments for district heating/cooling efficiency improvements

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-participant-not-found (err u301))
(define-constant err-insufficient-funds (err u302))
(define-constant err-invalid-baseline (err u303))
(define-constant err-period-not-complete (err u304))
(define-constant err-already-paid (err u305))
(define-constant err-unauthorized (err u306))
(define-constant err-invalid-parameters (err u307))

;; Payment rates (scaled by 1000)
(define-constant base-rate-per-mmbtu u10000) ;; $10.00 per MMBtu saved
(define-constant peak-hour-bonus-multiplier u1500) ;; 1.5x multiplier
(define-constant excellence-bonus-multiplier u2000) ;; 2.0x multiplier
(define-constant delta-t-improvement-threshold u500) ;; 5.00 C improvement

;; Performance thresholds
(define-constant baseline-period-blocks u4320) ;; ~30 days
(define-constant min-savings-threshold u100) ;; Minimum 1 MMBtu savings
(define-constant excellence-threshold u5000) ;; 50% improvement

;; Data Variables
(define-data-var total-participants uint u0)
(define-data-var total-payouts uint u0)
(define-data-var contract-balance uint u0)
(define-data-var payout-rate uint base-rate-per-mmbtu)

;; Data Maps

;; Participant registry
(define-map participants
  { participant-id: uint }
  {
    operator: principal,
    network-id: (string-ascii 50),
    enrollment-block: uint,
    active: bool,
    baseline-established: bool
  }
)

;; Baseline performance data
(define-map baseline-data
  { participant-id: uint }
  {
    avg-energy-consumption: uint,
    avg-supply-temp: uint,
    avg-return-temp: uint,
    avg-delta-t: uint,
    avg-losses: uint,
    baseline-period-start: uint,
    baseline-period-end: uint
  }
)

;; Performance period data
(define-map performance-data
  { participant-id: uint, period: uint }
  {
    energy-consumption: uint,
    avg-supply-temp: uint,
    avg-return-temp: uint,
    avg-delta-t: uint,
    losses: uint,
    period-start: uint,
    period-end: uint,
    submitted: bool
  }
)

;; Payout calculations
(define-map payouts
  { participant-id: uint, period: uint }
  {
    energy-saved: uint,
    delta-t-improvement: uint,
    base-payout: uint,
    bonus-payout: uint,
    total-payout: uint,
    paid: bool,
    calculated-at: uint
  }
)

;; Participant statistics
(define-map participant-stats
  { participant-id: uint }
  {
    total-periods: uint,
    total-energy-saved: uint,
    total-payouts-received: uint,
    best-performance-period: uint,
    last-payout-block: uint
  }
)

;; Peak hour performance tracking
(define-map peak-performance
  { participant-id: uint, period: uint }
  {
    peak-delta-t: uint,
    peak-efficiency: uint,
    peak-hours-count: uint,
    qualifies-for-bonus: bool
  }
)

;; Fund management
(define-map fund-deposits
  { depositor: principal, stacks-block-height: uint }
  { amount: uint, purpose: (string-ascii 100) }
)

;; Public Functions

;; Enroll a new participant
(define-public (enroll-participant (operator principal) (network-id (string-ascii 50)))
  (let
    (
      (participant-id (+ (var-get total-participants) u1))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set participants
      { participant-id: participant-id }
      {
        operator: operator,
        network-id: network-id,
        enrollment-block: stacks-block-height,
        active: true,
        baseline-established: false
      }
    )
    
    (map-set participant-stats
      { participant-id: participant-id }
      {
        total-periods: u0,
        total-energy-saved: u0,
        total-payouts-received: u0,
        best-performance-period: u0,
        last-payout-block: u0
      }
    )
    
    (var-set total-participants participant-id)
    (ok participant-id)
  )
)

;; Establish baseline performance
(define-public (set-baseline
  (participant-id uint)
  (avg-consumption uint)
  (avg-supply uint)
  (avg-return uint)
  (avg-losses uint))
  (let
    (
      (participant (unwrap! (map-get? participants { participant-id: participant-id }) err-participant-not-found))
      (delta-t (if (> avg-supply avg-return) (- avg-supply avg-return) u0))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get active participant) err-participant-not-found)
    (asserts! (> avg-consumption u0) err-invalid-baseline)
    
    (map-set baseline-data
      { participant-id: participant-id }
      {
        avg-energy-consumption: avg-consumption,
        avg-supply-temp: avg-supply,
        avg-return-temp: avg-return,
        avg-delta-t: delta-t,
        avg-losses: avg-losses,
        baseline-period-start: (- stacks-block-height baseline-period-blocks),
        baseline-period-end: stacks-block-height
      }
    )
    
    (map-set participants
      { participant-id: participant-id }
      (merge participant { baseline-established: true })
    )
    
    (ok true)
  )
)

;; Submit performance data for a period
(define-public (submit-performance
  (participant-id uint)
  (period uint)
  (consumption uint)
  (supply-temp uint)
  (return-temp uint)
  (losses uint))
  (let
    (
      (participant (unwrap! (map-get? participants { participant-id: participant-id }) err-participant-not-found))
      (delta-t (if (> supply-temp return-temp) (- supply-temp return-temp) u0))
    )
    (asserts! (or (is-eq tx-sender (get operator participant)) (is-eq tx-sender contract-owner)) err-unauthorized)
    (asserts! (get baseline-established participant) err-invalid-baseline)
    
    (map-set performance-data
      { participant-id: participant-id, period: period }
      {
        energy-consumption: consumption,
        avg-supply-temp: supply-temp,
        avg-return-temp: return-temp,
        avg-delta-t: delta-t,
        losses: losses,
        period-start: (- stacks-block-height baseline-period-blocks),
        period-end: stacks-block-height,
        submitted: true
      }
    )
    
    (ok true)
  )
)

;; Calculate and record payout
(define-public (calculate-payout (participant-id uint) (period uint))
  (let
    (
      (participant (unwrap! (map-get? participants { participant-id: participant-id }) err-participant-not-found))
      (baseline (unwrap! (map-get? baseline-data { participant-id: participant-id }) err-invalid-baseline))
      (performance (unwrap! (map-get? performance-data { participant-id: participant-id, period: period }) err-period-not-complete))
      (energy-saved (calculate-energy-savings baseline performance))
      (delta-improvement (calculate-delta-t-improvement baseline performance))
      (base-pay (calculate-base-payout energy-saved))
      (bonus (calculate-bonus-payout energy-saved delta-improvement))
      (total (+ base-pay bonus))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get submitted performance) err-period-not-complete)
    (asserts! (>= energy-saved min-savings-threshold) err-invalid-parameters)
    
    (map-set payouts
      { participant-id: participant-id, period: period }
      {
        energy-saved: energy-saved,
        delta-t-improvement: delta-improvement,
        base-payout: base-pay,
        bonus-payout: bonus,
        total-payout: total,
        paid: false,
        calculated-at: stacks-block-height
      }
    )
    
    (ok total)
  )
)

;; Process payout
(define-public (process-payout (participant-id uint) (period uint))
  (let
    (
      (participant (unwrap! (map-get? participants { participant-id: participant-id }) err-participant-not-found))
      (payout (unwrap! (map-get? payouts { participant-id: participant-id, period: period }) err-participant-not-found))
      (stats (unwrap! (map-get? participant-stats { participant-id: participant-id }) err-participant-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (get paid payout)) err-already-paid)
    (asserts! (>= (var-get contract-balance) (get total-payout payout)) err-insufficient-funds)
    
    ;; Mark as paid
    (map-set payouts
      { participant-id: participant-id, period: period }
      (merge payout { paid: true })
    )
    
    ;; Update statistics
    (map-set participant-stats
      { participant-id: participant-id }
      {
        total-periods: (+ (get total-periods stats) u1),
        total-energy-saved: (+ (get total-energy-saved stats) (get energy-saved payout)),
        total-payouts-received: (+ (get total-payouts-received stats) (get total-payout payout)),
        best-performance-period: (if (> (get energy-saved payout) (get best-performance-period stats)) 
                                     period 
                                     (get best-performance-period stats)),
        last-payout-block: stacks-block-height
      }
    )
    
    ;; Update contract balance and totals
    (var-set contract-balance (- (var-get contract-balance) (get total-payout payout)))
    (var-set total-payouts (+ (var-get total-payouts) u1))
    
    (ok (get total-payout payout))
  )
)

;; Deposit funds to contract
(define-public (deposit-funds (amount uint) (purpose (string-ascii 100)))
  (begin
    (asserts! (> amount u0) err-invalid-parameters)
    
    (map-set fund-deposits
      { depositor: tx-sender, stacks-block-height: stacks-block-height }
      { amount: amount, purpose: purpose }
    )
    
    (var-set contract-balance (+ (var-get contract-balance) amount))
    (ok true)
  )
)

;; Update payout rate
(define-public (set-payout-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-rate u0) err-invalid-parameters)
    (var-set payout-rate new-rate)
    (ok true)
  )
)

;; Deactivate participant
(define-public (deactivate-participant (participant-id uint))
  (let
    (
      (participant (unwrap! (map-get? participants { participant-id: participant-id }) err-participant-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set participants
      { participant-id: participant-id }
      (merge participant { active: false })
    )
    (ok true)
  )
)

;; Read-Only Functions

;; Get participant details
(define-read-only (get-participant (participant-id uint))
  (map-get? participants { participant-id: participant-id })
)

;; Get baseline data
(define-read-only (get-baseline (participant-id uint))
  (map-get? baseline-data { participant-id: participant-id })
)

;; Get performance data
(define-read-only (get-performance (participant-id uint) (period uint))
  (map-get? performance-data { participant-id: participant-id, period: period })
)

;; Get payout details
(define-read-only (get-payout (participant-id uint) (period uint))
  (map-get? payouts { participant-id: participant-id, period: period })
)

;; Get participant statistics
(define-read-only (get-participant-stats (participant-id uint))
  (map-get? participant-stats { participant-id: participant-id })
)

;; Get contract balance
(define-read-only (get-contract-balance)
  (ok (var-get contract-balance))
)

;; Get total participants
(define-read-only (get-total-participants)
  (ok (var-get total-participants))
)

;; Get total payouts
(define-read-only (get-total-payouts)
  (ok (var-get total-payouts))
)

;; Get current payout rate
(define-read-only (get-payout-rate)
  (ok (var-get payout-rate))
)

;; Private Functions

;; Calculate energy savings
(define-private (calculate-energy-savings
  (baseline (tuple (avg-energy-consumption uint) (avg-supply-temp uint) (avg-return-temp uint) (avg-delta-t uint) (avg-losses uint) (baseline-period-start uint) (baseline-period-end uint)))
  (performance (tuple (energy-consumption uint) (avg-supply-temp uint) (avg-return-temp uint) (avg-delta-t uint) (losses uint) (period-start uint) (period-end uint) (submitted bool))))
  (if (> (get avg-energy-consumption baseline) (get energy-consumption performance))
    (- (get avg-energy-consumption baseline) (get energy-consumption performance))
    u0)
)

;; Calculate delta-T improvement
(define-private (calculate-delta-t-improvement
  (baseline (tuple (avg-energy-consumption uint) (avg-supply-temp uint) (avg-return-temp uint) (avg-delta-t uint) (avg-losses uint) (baseline-period-start uint) (baseline-period-end uint)))
  (performance (tuple (energy-consumption uint) (avg-supply-temp uint) (avg-return-temp uint) (avg-delta-t uint) (losses uint) (period-start uint) (period-end uint) (submitted bool))))
  (if (> (get avg-delta-t performance) (get avg-delta-t baseline))
    (- (get avg-delta-t performance) (get avg-delta-t baseline))
    u0)
)

;; Calculate base payout
(define-private (calculate-base-payout (energy-saved uint))
  (/ (* energy-saved (var-get payout-rate)) u1000)
)

;; Calculate bonus payout
(define-private (calculate-bonus-payout (energy-saved uint) (delta-improvement uint))
  (let
    (
      (base (calculate-base-payout energy-saved))
      (has-delta-bonus (>= delta-improvement delta-t-improvement-threshold))
      (multiplier (if has-delta-bonus peak-hour-bonus-multiplier u1000))
    )
    (if has-delta-bonus
      (/ (* base (- multiplier u1000)) u1000)
      u0)
  )
)

