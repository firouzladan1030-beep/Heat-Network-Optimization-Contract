;; title: network-metering
;; version: 1.0.0
;; summary: Supply/return temps, flow, substation meter VEE
;; description: Validates, estimates, and detects errors in district heating/cooling metering data

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-invalid-reading (err u101))
(define-constant err-meter-exists (err u102))
(define-constant err-meter-not-found (err u103))
(define-constant err-invalid-temperature (err u104))
(define-constant err-invalid-flow (err u105))
(define-constant err-validation-failed (err u106))
(define-constant err-unauthorized (err u107))

;; Validation thresholds
(define-constant min-supply-temp u3000) ;; 30.00 C (scaled by 100)
(define-constant max-supply-temp u15000) ;; 150.00 C
(define-constant min-return-temp u1000) ;; 10.00 C
(define-constant max-return-temp u10000) ;; 100.00 C
(define-constant min-flow-rate u0)
(define-constant max-flow-rate u100000) ;; 1000.00 cubic meters per hour (scaled by 100)
(define-constant validation-tolerance u5) ;; 5% tolerance

;; Data Variables
(define-data-var total-meters uint u0)
(define-data-var total-readings uint u0)
(define-data-var validation-enabled bool true)

;; Data Maps

;; Meter registry: meter-id -> meter details
(define-map meters
  { meter-id: uint }
  {
    location: (string-ascii 100),
    owner: principal,
    installed-at: uint,
    active: bool,
    meter-type: (string-ascii 20)
  }
)

;; Meter readings: meter-id + stacks-block-height -> reading data
(define-map meter-readings
  { meter-id: uint, stacks-block-height: uint }
  {
    supply-temp: uint,
    return-temp: uint,
    flow-rate: uint,
    energy-consumed: uint,
    timestamp: uint,
    validated: bool,
    validator: (optional principal)
  }
)

;; Operator authorization
(define-map authorized-operators
  { operator: principal }
  { authorized: bool, authorized-at: uint }
)

;; Meter statistics
(define-map meter-stats
  { meter-id: uint }
  {
    total-readings: uint,
    last-reading-block: uint,
    avg-supply-temp: uint,
    avg-return-temp: uint,
    avg-flow-rate: uint,
    total-energy: uint
  }
)

;; Validation error log
(define-map validation-errors
  { meter-id: uint, stacks-block-height: uint }
  {
    error-code: uint,
    error-description: (string-ascii 100),
    recorded-at: uint
  }
)

;; Public Functions

;; Register a new meter
(define-public (register-meter (location (string-ascii 100)) (meter-type (string-ascii 20)))
  (let
    (
      (meter-id (+ (var-get total-meters) u1))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-none (map-get? meters { meter-id: meter-id })) err-meter-exists)
    
    (map-set meters
      { meter-id: meter-id }
      {
        location: location,
        owner: tx-sender,
        installed-at: stacks-block-height,
        active: true,
        meter-type: meter-type
      }
    )
    
    (map-set meter-stats
      { meter-id: meter-id }
      {
        total-readings: u0,
        last-reading-block: u0,
        avg-supply-temp: u0,
        avg-return-temp: u0,
        avg-flow-rate: u0,
        total-energy: u0
      }
    )
    
    (var-set total-meters meter-id)
    (ok meter-id)
  )
)

;; Submit meter reading
(define-public (submit-reading (meter-id uint) (supply-temp uint) (return-temp uint) (flow-rate uint))
  (let
    (
      (meter (unwrap! (map-get? meters { meter-id: meter-id }) err-meter-not-found))
      (energy (calculate-energy supply-temp return-temp flow-rate))
      (is-valid (validate-reading supply-temp return-temp flow-rate))
    )
    (asserts! (get active meter) err-meter-not-found)
    (asserts! (or (is-eq tx-sender (get owner meter)) (is-authorized-operator tx-sender)) err-unauthorized)
    
    (if (var-get validation-enabled)
      (asserts! is-valid err-validation-failed)
      true
    )
    
    (map-set meter-readings
      { meter-id: meter-id, stacks-block-height: stacks-block-height }
      {
        supply-temp: supply-temp,
        return-temp: return-temp,
        flow-rate: flow-rate,
        energy-consumed: energy,
        timestamp: stacks-block-height,
        validated: is-valid,
        validator: (some tx-sender)
      }
    )
    
    (update-meter-statistics meter-id supply-temp return-temp flow-rate energy)
    (var-set total-readings (+ (var-get total-readings) u1))
    
    (ok true)
  )
)

;; Authorize operator
(define-public (authorize-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-operators
      { operator: operator }
      { authorized: true, authorized-at: stacks-block-height }
    )
    (ok true)
  )
)

;; Revoke operator authorization
(define-public (revoke-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-operators
      { operator: operator }
      { authorized: false, authorized-at: stacks-block-height }
    )
    (ok true)
  )
)

;; Deactivate meter
(define-public (deactivate-meter (meter-id uint))
  (let
    (
      (meter (unwrap! (map-get? meters { meter-id: meter-id }) err-meter-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set meters
      { meter-id: meter-id }
      (merge meter { active: false })
    )
    (ok true)
  )
)

;; Toggle validation
(define-public (set-validation (enabled bool))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set validation-enabled enabled)
    (ok true)
  )
)

;; Read-Only Functions

;; Get meter details
(define-read-only (get-meter (meter-id uint))
  (map-get? meters { meter-id: meter-id })
)

;; Get meter reading
(define-read-only (get-reading (meter-id uint) (stacks-block-height-param uint))
  (map-get? meter-readings { meter-id: meter-id, stacks-block-height: stacks-block-height-param })
)

;; Get meter statistics
(define-read-only (get-meter-statistics (meter-id uint))
  (map-get? meter-stats { meter-id: meter-id })
)

;; Check if operator is authorized
(define-read-only (is-authorized-operator (operator principal))
  (default-to false (get authorized (map-get? authorized-operators { operator: operator })))
)

;; Get total meters
(define-read-only (get-total-meters)
  (ok (var-get total-meters))
)

;; Get total readings
(define-read-only (get-total-readings)
  (ok (var-get total-readings))
)

;; Validate reading parameters
(define-read-only (check-reading-validity (supply-temp uint) (return-temp uint) (flow-rate uint))
  (ok (validate-reading supply-temp return-temp flow-rate))
)

;; Private Functions

;; Validate meter reading
(define-private (validate-reading (supply-temp uint) (return-temp uint) (flow-rate uint))
  (and
    (and (>= supply-temp min-supply-temp) (<= supply-temp max-supply-temp))
    (and (>= return-temp min-return-temp) (<= return-temp max-return-temp))
    (and (>= flow-rate min-flow-rate) (<= flow-rate max-flow-rate))
    (> supply-temp return-temp)
  )
)

;; Calculate energy consumed (simplified formula)
;; Energy = flow-rate * (supply-temp - return-temp) * constant
(define-private (calculate-energy (supply-temp uint) (return-temp uint) (flow-rate uint))
  (let
    (
      (temp-diff (if (> supply-temp return-temp) (- supply-temp return-temp) u0))
    )
    (/ (* (* flow-rate temp-diff) u4186) u1000000) ;; Using water specific heat constant
  )
)

;; Update meter statistics
(define-private (update-meter-statistics (meter-id uint) (supply-temp uint) (return-temp uint) (flow-rate uint) (energy uint))
  (let
    (
      (stats (unwrap! (map-get? meter-stats { meter-id: meter-id }) false))
      (readings-count (+ (get total-readings stats) u1))
      (new-avg-supply (/ (+ (* (get avg-supply-temp stats) (get total-readings stats)) supply-temp) readings-count))
      (new-avg-return (/ (+ (* (get avg-return-temp stats) (get total-readings stats)) return-temp) readings-count))
      (new-avg-flow (/ (+ (* (get avg-flow-rate stats) (get total-readings stats)) flow-rate) readings-count))
    )
    (map-set meter-stats
      { meter-id: meter-id }
      {
        total-readings: readings-count,
        last-reading-block: stacks-block-height,
        avg-supply-temp: new-avg-supply,
        avg-return-temp: new-avg-return,
        avg-flow-rate: new-avg-flow,
        total-energy: (+ (get total-energy stats) energy)
      }
    )
    true
  )
)

