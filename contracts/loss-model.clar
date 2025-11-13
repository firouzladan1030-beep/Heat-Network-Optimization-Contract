;; title: loss-model
;; version: 1.0.0
;; summary: Pipe heat loss inference with weather and soil data
;; description: Calculates and models heat losses in district heating networks using environmental data

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-invalid-pipe (err u201))
(define-constant err-pipe-not-found (err u202))
(define-constant err-invalid-weather (err u203))
(define-constant err-calculation-error (err u204))
(define-constant err-unauthorized (err u205))
(define-constant err-invalid-parameters (err u206))

;; Physical constants (scaled by 1000)
(define-constant water-density u1000) ;; kg per cubic meter
(define-constant water-specific-heat u4186) ;; J per kg per K
(define-constant seconds-per-hour u3600)
(define-constant default-soil-conductivity u1500) ;; W per m per K times 1000
(define-constant insulation-r-value u3000) ;; R-value * 1000

;; Temperature and weather limits
(define-constant min-ambient-temp u22315) ;; -50 C in Kelvin * 100
(define-constant max-ambient-temp u32315) ;; 50 C in Kelvin * 100
(define-constant min-soil-temp u27315) ;; 0 C in Kelvin * 100
(define-constant max-soil-temp u30315) ;; 30 C in Kelvin * 100

;; Data Variables
(define-data-var total-pipes uint u0)
(define-data-var total-calculations uint u0)
(define-data-var weather-oracle principal tx-sender)

;; Data Maps

;; Pipe registry
(define-map pipes
  { pipe-id: uint }
  {
    length: uint,
    diameter: uint,
    insulation-thickness: uint,
    installation-depth: uint,
    location: (string-ascii 100),
    active: bool,
    installed-at: uint
  }
)

;; Weather data records
(define-map weather-data
  { location-id: uint, timestamp: uint }
  {
    ambient-temp: uint,
    soil-temp: uint,
    humidity: uint,
    wind-speed: uint,
    recorded-by: principal
  }
)

;; Heat loss calculations
(define-map loss-calculations
  { pipe-id: uint, stacks-block-height: uint }
  {
    supply-temp: uint,
    return-temp: uint,
    flow-rate: uint,
    ambient-temp: uint,
    soil-temp: uint,
    calculated-loss: uint,
    loss-percentage: uint,
    timestamp: uint
  }
)

;; Pipe loss statistics
(define-map pipe-statistics
  { pipe-id: uint }
  {
    total-calculations: uint,
    avg-loss: uint,
    max-loss: uint,
    min-loss: uint,
    total-energy-lost: uint,
    last-calculation: uint
  }
)

;; Seasonal adjustment factors
(define-map seasonal-factors
  { season: (string-ascii 10) }
  { adjustment-factor: uint }
)

;; Authorized data providers
(define-map authorized-providers
  { provider: principal }
  { authorized: bool, authorized-at: uint }
)

;; Public Functions

;; Register a new pipe
(define-public (register-pipe 
  (length uint) 
  (diameter uint) 
  (insulation-thickness uint) 
  (installation-depth uint)
  (location (string-ascii 100)))
  (let
    (
      (pipe-id (+ (var-get total-pipes) u1))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (and (> length u0) (> diameter u0)) err-invalid-parameters)
    
    (map-set pipes
      { pipe-id: pipe-id }
      {
        length: length,
        diameter: diameter,
        insulation-thickness: insulation-thickness,
        installation-depth: installation-depth,
        location: location,
        active: true,
        installed-at: stacks-block-height
      }
    )
    
    (map-set pipe-statistics
      { pipe-id: pipe-id }
      {
        total-calculations: u0,
        avg-loss: u0,
        max-loss: u0,
        min-loss: u999999999,
        total-energy-lost: u0,
        last-calculation: u0
      }
    )
    
    (var-set total-pipes pipe-id)
    (ok pipe-id)
  )
)

;; Submit weather data
(define-public (submit-weather-data
  (location-id uint)
  (ambient-temp uint)
  (soil-temp uint)
  (humidity uint)
  (wind-speed uint))
  (begin
    (asserts! (or (is-eq tx-sender (var-get weather-oracle)) (is-authorized-provider tx-sender)) err-unauthorized)
    (asserts! (and (>= ambient-temp min-ambient-temp) (<= ambient-temp max-ambient-temp)) err-invalid-weather)
    (asserts! (and (>= soil-temp min-soil-temp) (<= soil-temp max-soil-temp)) err-invalid-weather)
    
    (map-set weather-data
      { location-id: location-id, timestamp: stacks-block-height }
      {
        ambient-temp: ambient-temp,
        soil-temp: soil-temp,
        humidity: humidity,
        wind-speed: wind-speed,
        recorded-by: tx-sender
      }
    )
    (ok true)
  )
)

;; Calculate pipe heat loss
(define-public (calculate-heat-loss
  (pipe-id uint)
  (supply-temp uint)
  (return-temp uint)
  (flow-rate uint)
  (location-id uint))
  (let
    (
      (pipe (unwrap! (map-get? pipes { pipe-id: pipe-id }) err-pipe-not-found))
      (weather (unwrap! (map-get? weather-data { location-id: location-id, timestamp: stacks-block-height }) err-invalid-weather))
      (loss (compute-heat-loss pipe supply-temp return-temp flow-rate weather))
      (loss-pct (calculate-loss-percentage loss supply-temp return-temp flow-rate))
    )
    (asserts! (get active pipe) err-pipe-not-found)
    
    (map-set loss-calculations
      { pipe-id: pipe-id, stacks-block-height: stacks-block-height }
      {
        supply-temp: supply-temp,
        return-temp: return-temp,
        flow-rate: flow-rate,
        ambient-temp: (get ambient-temp weather),
        soil-temp: (get soil-temp weather),
        calculated-loss: loss,
        loss-percentage: loss-pct,
        timestamp: stacks-block-height
      }
    )
    
    (update-pipe-statistics pipe-id loss)
    (var-set total-calculations (+ (var-get total-calculations) u1))
    
    (ok loss)
  )
)

;; Set seasonal adjustment factor
(define-public (set-seasonal-factor (season (string-ascii 10)) (factor uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set seasonal-factors
      { season: season }
      { adjustment-factor: factor }
    )
    (ok true)
  )
)

;; Authorize weather data provider
(define-public (authorize-provider (provider principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-providers
      { provider: provider }
      { authorized: true, authorized-at: stacks-block-height }
    )
    (ok true)
  )
)

;; Update weather oracle
(define-public (set-weather-oracle (new-oracle principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set weather-oracle new-oracle)
    (ok true)
  )
)

;; Deactivate pipe
(define-public (deactivate-pipe (pipe-id uint))
  (let
    (
      (pipe (unwrap! (map-get? pipes { pipe-id: pipe-id }) err-pipe-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set pipes
      { pipe-id: pipe-id }
      (merge pipe { active: false })
    )
    (ok true)
  )
)

;; Read-Only Functions

;; Get pipe details
(define-read-only (get-pipe (pipe-id uint))
  (map-get? pipes { pipe-id: pipe-id })
)

;; Get weather data
(define-read-only (get-weather (location-id uint) (timestamp uint))
  (map-get? weather-data { location-id: location-id, timestamp: timestamp })
)

;; Get loss calculation
(define-read-only (get-loss-calculation (pipe-id uint) (stacks-block-height-param uint))
  (map-get? loss-calculations { pipe-id: pipe-id, stacks-block-height: stacks-block-height-param })
)

;; Get pipe statistics
(define-read-only (get-pipe-stats (pipe-id uint))
  (map-get? pipe-statistics { pipe-id: pipe-id })
)

;; Get seasonal factor
(define-read-only (get-seasonal-factor (season (string-ascii 10)))
  (default-to u1000 (get adjustment-factor (map-get? seasonal-factors { season: season })))
)

;; Check if provider is authorized
(define-read-only (is-authorized-provider (provider principal))
  (default-to false (get authorized (map-get? authorized-providers { provider: provider })))
)

;; Get total pipes
(define-read-only (get-total-pipes)
  (ok (var-get total-pipes))
)

;; Get total calculations
(define-read-only (get-total-calculations)
  (ok (var-get total-calculations))
)

;; Estimate heat loss for planning
(define-read-only (estimate-loss
  (pipe-length uint)
  (pipe-diameter uint)
  (supply-temp uint)
  (ambient-temp uint))
  (let
    (
      (temp-diff (if (> supply-temp ambient-temp) (- supply-temp ambient-temp) u0))
      (surface-area (/ (* pipe-length pipe-diameter u314) u100))
      (heat-transfer-coeff u50)
    )
    (ok (/ (* (* surface-area temp-diff) heat-transfer-coeff) u10000))
  )
)

;; Private Functions

;; Compute heat loss using pipe and weather data
(define-private (compute-heat-loss
  (pipe (tuple (length uint) (diameter uint) (insulation-thickness uint) (installation-depth uint) (location (string-ascii 100)) (active bool) (installed-at uint)))
  (supply-temp uint)
  (return-temp uint)
  (flow-rate uint)
  (weather (tuple (ambient-temp uint) (soil-temp uint) (humidity uint) (wind-speed uint) (recorded-by principal))))
  (let
    (
      (avg-pipe-temp (/ (+ supply-temp return-temp) u2))
      (temp-diff (if (> avg-pipe-temp (get soil-temp weather)) 
                    (- avg-pipe-temp (get soil-temp weather)) 
                    u0))
      (pipe-surface (/ (* (get length pipe) (get diameter pipe) u314) u100))
      (insulation-factor (if (> (get insulation-thickness pipe) u0)
                           (/ u10000 (+ u10000 (* (get insulation-thickness pipe) u100)))
                           u5000))
      (base-loss (/ (* (* pipe-surface temp-diff) insulation-factor) u10000))
    )
    base-loss
  )
)

;; Calculate loss as percentage of total energy
(define-private (calculate-loss-percentage
  (loss uint)
  (supply-temp uint)
  (return-temp uint)
  (flow-rate uint))
  (let
    (
      (temp-diff (if (> supply-temp return-temp) (- supply-temp return-temp) u1))
      (total-energy (/ (* flow-rate temp-diff) u100))
    )
    (if (> total-energy u0)
      (/ (* loss u10000) total-energy)
      u0)
  )
)

;; Update pipe statistics
(define-private (update-pipe-statistics (pipe-id uint) (loss uint))
  (let
    (
      (stats (unwrap! (map-get? pipe-statistics { pipe-id: pipe-id }) false))
      (calc-count (+ (get total-calculations stats) u1))
      (new-avg (/ (+ (* (get avg-loss stats) (get total-calculations stats)) loss) calc-count))
      (new-max (if (> loss (get max-loss stats)) loss (get max-loss stats)))
      (new-min (if (< loss (get min-loss stats)) loss (get min-loss stats)))
    )
    (map-set pipe-statistics
      { pipe-id: pipe-id }
      {
        total-calculations: calc-count,
        avg-loss: new-avg,
        max-loss: new-max,
        min-loss: new-min,
        total-energy-lost: (+ (get total-energy-lost stats) loss),
        last-calculation: stacks-block-height
      }
    )
    true
  )
)

