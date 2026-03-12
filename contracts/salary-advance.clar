;; Salary Advance Platform Smart Contract
;; A blockchain-based system for employees to borrow from future wages using reputation scores

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-invalid-amount (err u105))
(define-constant err-platform-paused (err u106))
(define-constant err-advance-limit-exceeded (err u107))
(define-constant err-employee-inactive (err u108))
(define-constant err-outstanding-balance (err u109))
(define-constant err-invalid-reputation (err u110))

;; Data Variables
(define-data-var platform-paused bool false)
(define-data-var base-advance-percentage uint u40)
(define-data-var max-advance-amount uint u5000000000)
(define-data-var total-employees uint u0)
(define-data-var total-advances-issued uint u0)
(define-data-var total-amount-advanced uint u0)
(define-data-var total-amount-repaid uint u0)
(define-data-var minimum-reputation-score uint u100)

;; Data Maps
(define-map employees
  principal
  {
    monthly-salary: uint,
    reputation-score: uint,
    total-borrowed: uint,
    total-repaid: uint,
    outstanding-balance: uint,
    advance-count: uint,
    repayment-count: uint,
    registration-height: uint,
    last-advance-height: uint,
    is-active: bool
  }
)

(define-map advance-requests
  { employee: principal, request-id: uint }
  {
    amount: uint,
    request-height: uint,
    approval-height: uint,
    status: (string-ascii 20),
    repaid-amount: uint,
    is-fully-repaid: bool
  }
)

(define-map employee-advance-counter
  principal
  uint
)

(define-map repayment-history
  { employee: principal, repayment-id: uint }
  {
    amount: uint,
    advance-request-id: uint,
    repayment-height: uint,
    reputation-impact: int
  }
)

(define-map employee-repayment-counter
  principal
  uint
)

;; Private Functions

(define-private (calculate-max-advance (salary uint) (reputation uint))
  (let
    (
      (base-amount (/ (* salary (var-get base-advance-percentage)) u100))
      (reputation-multiplier (+ u100 (/ reputation u10)))
      (calculated-amount (/ (* base-amount reputation-multiplier) u100))
    )
    (if (> calculated-amount (var-get max-advance-amount))
      (var-get max-advance-amount)
      calculated-amount
    )
  )
)

(define-private (update-reputation-on-advance (employee principal) (amount uint))
  (let
    (
      (employee-data (unwrap! (map-get? employees employee) false))
      (current-reputation (get reputation-score employee-data))
      (new-reputation (if (> current-reputation u5) (- current-reputation u5) u0))
    )
    (map-set employees employee (merge employee-data { reputation-score: new-reputation }))
    true
  )
)

(define-private (update-reputation-on-repayment (employee principal) (amount uint) (was-on-time bool))
  (let
    (
      (employee-data (unwrap! (map-get? employees employee) false))
      (current-reputation (get reputation-score employee-data))
      (reputation-change (if was-on-time u15 u5))
      (new-reputation (if (< (+ current-reputation reputation-change) u1000)
                         (+ current-reputation reputation-change)
                         u1000))
    )
    (map-set employees employee (merge employee-data { reputation-score: new-reputation }))
    true
  )
)

(define-private (record-advance-internally (employee principal) (amount uint) (request-id uint))
  (begin
    (map-set advance-requests
      { employee: employee, request-id: request-id }
      {
        amount: amount,
        request-height: stacks-block-height,
        approval-height: stacks-block-height,
        status: "approved",
        repaid-amount: u0,
        is-fully-repaid: false
      }
    )
    (var-set total-advances-issued (+ (var-get total-advances-issued) u1))
    (var-set total-amount-advanced (+ (var-get total-amount-advanced) amount))
    true
  )
)

;; Public Functions

(define-public (register-employee (employee principal) (monthly-salary uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-none (map-get? employees employee)) err-already-exists)
    (asserts! (> monthly-salary u0) err-invalid-amount)
    (map-set employees employee
      {
        monthly-salary: monthly-salary,
        reputation-score: u500,
        total-borrowed: u0,
        total-repaid: u0,
        outstanding-balance: u0,
        advance-count: u0,
        repayment-count: u0,
        registration-height: stacks-block-height,
        last-advance-height: u0,
        is-active: true
      }
    )
    (map-set employee-advance-counter employee u0)
    (map-set employee-repayment-counter employee u0)
    (var-set total-employees (+ (var-get total-employees) u1))
    (ok true)
  )
)

(define-public (update-employee-salary (employee principal) (new-salary uint))
  (let
    (
      (employee-data (unwrap! (map-get? employees employee) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-salary u0) err-invalid-amount)
    (map-set employees employee (merge employee-data { monthly-salary: new-salary }))
    (ok true)
  )
)

(define-public (deactivate-employee (employee principal))
  (let
    (
      (employee-data (unwrap! (map-get? employees employee) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get outstanding-balance employee-data) u0) err-outstanding-balance)
    (map-set employees employee (merge employee-data { is-active: false }))
    (ok true)
  )
)

(define-public (request-advance (amount uint))
  (let
    (
      (employee-data (unwrap! (map-get? employees tx-sender) err-not-found))
      (current-counter (default-to u0 (map-get? employee-advance-counter tx-sender)))
      (max-allowed (calculate-max-advance (get monthly-salary employee-data) (get reputation-score employee-data)))
      (new-outstanding (+ (get outstanding-balance employee-data) amount))
    )
    (asserts! (not (var-get platform-paused)) err-platform-paused)
    (asserts! (get is-active employee-data) err-employee-inactive)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (<= amount max-allowed) err-advance-limit-exceeded)
    (asserts! (>= (get reputation-score employee-data) (var-get minimum-reputation-score)) err-invalid-reputation)
    
    (map-set employees tx-sender (merge employee-data
      {
        total-borrowed: (+ (get total-borrowed employee-data) amount),
        outstanding-balance: new-outstanding,
        advance-count: (+ (get advance-count employee-data) u1),
        last-advance-height: stacks-block-height
      }
    ))
    
    (map-set employee-advance-counter tx-sender (+ current-counter u1))
    (record-advance-internally tx-sender amount current-counter)
    (update-reputation-on-advance tx-sender amount)
    
    (ok current-counter)
  )
)

(define-public (record-repayment (employee principal) (amount uint) (advance-request-id uint))
  (let
    (
      (employee-data (unwrap! (map-get? employees employee) err-not-found))
      (advance-data (unwrap! (map-get? advance-requests { employee: employee, request-id: advance-request-id }) err-not-found))
      (current-repayment-counter (default-to u0 (map-get? employee-repayment-counter employee)))
      (new-outstanding (if (>= (get outstanding-balance employee-data) amount)
                          (- (get outstanding-balance employee-data) amount)
                          u0))
      (new-repaid-amount (+ (get repaid-amount advance-data) amount))
      (is-fully-repaid (>= new-repaid-amount (get amount advance-data)))
      (blocks-since-advance (- stacks-block-height (get approval-height advance-data)))
      (was-timely (< blocks-since-advance u4320))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (<= amount (get outstanding-balance employee-data)) err-invalid-amount)
    
    (map-set employees employee (merge employee-data
      {
        total-repaid: (+ (get total-repaid employee-data) amount),
        outstanding-balance: new-outstanding,
        repayment-count: (+ (get repayment-count employee-data) u1)
      }
    ))
    
    (map-set advance-requests { employee: employee, request-id: advance-request-id } (merge advance-data
      {
        repaid-amount: new-repaid-amount,
        is-fully-repaid: is-fully-repaid
      }
    ))
    
    (map-set repayment-history
      { employee: employee, repayment-id: current-repayment-counter }
      {
        amount: amount,
        advance-request-id: advance-request-id,
        repayment-height: stacks-block-height,
        reputation-impact: (if was-timely 15 5)
      }
    )
    
    (map-set employee-repayment-counter employee (+ current-repayment-counter u1))
    (update-reputation-on-repayment employee amount was-timely)
    (var-set total-amount-repaid (+ (var-get total-amount-repaid) amount))
    
    (ok true)
  )
)

(define-public (adjust-reputation-manually (employee principal) (new-score uint))
  (let
    (
      (employee-data (unwrap! (map-get? employees employee) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-score u1000) err-invalid-reputation)
    (map-set employees employee (merge employee-data { reputation-score: new-score }))
    (ok true)
  )
)

(define-public (set-base-advance-percentage (new-percentage uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-percentage u100) err-invalid-amount)
    (var-set base-advance-percentage new-percentage)
    (ok true)
  )
)

(define-public (set-max-advance-amount (new-max uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-max u0) err-invalid-amount)
    (var-set max-advance-amount new-max)
    (ok true)
  )
)

(define-public (set-minimum-reputation (new-minimum uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-minimum u1000) err-invalid-reputation)
    (var-set minimum-reputation-score new-minimum)
    (ok true)
  )
)

(define-public (toggle-platform-pause)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set platform-paused (not (var-get platform-paused)))
    (ok (var-get platform-paused))
  )
)

;; Read-Only Functions

(define-read-only (get-employee-info (employee principal))
  (map-get? employees employee)
)

(define-read-only (get-advance-details (employee principal) (request-id uint))
  (map-get? advance-requests { employee: employee, request-id: request-id })
)

(define-read-only (get-repayment-details (employee principal) (repayment-id uint))
  (map-get? repayment-history { employee: employee, repayment-id: repayment-id })
)

(define-read-only (get-employee-advance-count (employee principal))
  (default-to u0 (map-get? employee-advance-counter employee))
)

(define-read-only (get-employee-repayment-count (employee principal))
  (default-to u0 (map-get? employee-repayment-counter employee))
)

(define-read-only (calculate-available-advance (employee principal))
  (match (map-get? employees employee)
    employee-data
      (let
        (
          (max-amount (calculate-max-advance (get monthly-salary employee-data) (get reputation-score employee-data)))
          (current-outstanding (get outstanding-balance employee-data))
        )
        (ok (if (> max-amount current-outstanding) (- max-amount current-outstanding) u0))
      )
    err-not-found
  )
)

(define-read-only (get-platform-stats)
  (ok {
    total-employees: (var-get total-employees),
    total-advances-issued: (var-get total-advances-issued),
    total-amount-advanced: (var-get total-amount-advanced),
    total-amount-repaid: (var-get total-amount-repaid),
    platform-paused: (var-get platform-paused),
    base-advance-percentage: (var-get base-advance-percentage),
    max-advance-amount: (var-get max-advance-amount),
    minimum-reputation-score: (var-get minimum-reputation-score)
  })
)

(define-read-only (is-employee-eligible (employee principal))
  (match (map-get? employees employee)
    employee-data
      (ok (and
        (get is-active employee-data)
        (>= (get reputation-score employee-data) (var-get minimum-reputation-score))
        (not (var-get platform-paused))
      ))
    err-not-found
  )
)

(define-read-only (get-contract-owner)
  (ok contract-owner)
)

(define-read-only (is-platform-paused)
  (ok (var-get platform-paused))
)

(define-read-only (get-base-percentage)
  (ok (var-get base-advance-percentage))
)

(define-read-only (get-max-advance)
  (ok (var-get max-advance-amount))
)

(define-read-only (get-minimum-reputation)
  (ok (var-get minimum-reputation-score))
)

;; title: salary-advance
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

