;; disaster-relief
;; Verifies disaster-affected beneficiaries, tracks fund distribution, and ensures transparent allocation

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-not-found (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-already-disbursed (err u105))
(define-constant err-not-verified (err u106))
(define-constant err-invalid-amount (err u107))

;; Disaster status
(define-constant status-active u1)
(define-constant status-distributed u2)
(define-constant status-closed u3)

;; Data Variables
(define-data-var disaster-nonce uint u0)
(define-data-var beneficiary-nonce uint u0)
(define-data-var total-funds-distributed uint u0)

;; Data Maps

;; Disaster events
(define-map disasters
  uint
  {
    name: (string-ascii 100),
    location: (string-ascii 100),
    total-allocation: uint,
    distributed-amount: uint,
    status: uint,
    created-at: uint,
    beneficiary-count: uint
  }
)

;; Beneficiary records
(define-map beneficiaries
  uint
  {
    disaster-id: uint,
    address: principal,
    identity-hash: (buff 32),
    verified: bool,
    allocation-amount: uint,
    disbursed: bool,
    disbursed-at: (optional uint),
    verifier: (optional principal)
  }
)

;; Maps disaster to beneficiary IDs
(define-map disaster-beneficiaries
  uint
  (list 500 uint)
)

;; Authorized verifiers
(define-map authorized-verifiers
  principal
  {
    name: (string-ascii 100),
    active: bool,
    verifications-count: uint
  }
)

;; Fund pool for disasters
(define-map disaster-funds
  uint
  uint ;; available balance
)

;; Public Functions

;; Register disaster event
(define-public (register-disaster
  (name (string-ascii 100))
  (location (string-ascii 100))
  (total-allocation uint)
)
  (let
    ((disaster-id (var-get disaster-nonce)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> total-allocation u0) err-invalid-amount)
    
    (map-set disasters disaster-id {
      name: name,
      location: location,
      total-allocation: total-allocation,
      distributed-amount: u0,
      status: status-active,
      created-at: block-height,
      beneficiary-count: u0
    })
    
    (map-set disaster-funds disaster-id u0)
    (var-set disaster-nonce (+ disaster-id u1))
    (ok disaster-id)
  )
)

;; Add funds to disaster pool
(define-public (add-funds (disaster-id uint) (amount uint))
  (let
    (
      (disaster (unwrap! (map-get? disasters disaster-id) err-not-found))
      (current-funds (default-to u0 (map-get? disaster-funds disaster-id)))
    )
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Transfer funds to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    (map-set disaster-funds disaster-id (+ current-funds amount))
    (ok true)
  )
)

;; Register beneficiary
(define-public (register-beneficiary
  (disaster-id uint)
  (beneficiary principal)
  (identity-hash (buff 32))
  (allocation-amount uint)
)
  (let
    (
      (disaster (unwrap! (map-get? disasters disaster-id) err-not-found))
      (beneficiary-id (var-get beneficiary-nonce))
      (disaster-ben-list (default-to (list) (map-get? disaster-beneficiaries disaster-id)))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status disaster) status-active) err-not-found)
    (asserts! (> allocation-amount u0) err-invalid-amount)
    
    (map-set beneficiaries beneficiary-id {
      disaster-id: disaster-id,
      address: beneficiary,
      identity-hash: identity-hash,
      verified: false,
      allocation-amount: allocation-amount,
      disbursed: false,
      disbursed-at: none,
      verifier: none
    })
    
    (map-set disaster-beneficiaries disaster-id
      (unwrap! (as-max-len? (append disaster-ben-list beneficiary-id) u500) err-invalid-amount)
    )
    
    (map-set disasters disaster-id
      (merge disaster { beneficiary-count: (+ (get beneficiary-count disaster) u1) })
    )
    
    (var-set beneficiary-nonce (+ beneficiary-id u1))
    (ok beneficiary-id)
  )
)

;; Authorize verifier
(define-public (authorize-verifier (verifier principal) (name (string-ascii 100)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-verifiers verifier {
      name: name,
      active: true,
      verifications-count: u0
    })
    (ok true)
  )
)

;; Verify beneficiary
(define-public (verify-beneficiary (beneficiary-id uint))
  (let
    (
      (beneficiary (unwrap! (map-get? beneficiaries beneficiary-id) err-not-found))
      (verifier-data (unwrap! (map-get? authorized-verifiers tx-sender) err-not-authorized))
    )
    (asserts! (get active verifier-data) err-not-authorized)
    (asserts! (not (get verified beneficiary)) err-already-exists)
    
    (map-set beneficiaries beneficiary-id
      (merge beneficiary {
        verified: true,
        verifier: (some tx-sender)
      })
    )
    
    (map-set authorized-verifiers tx-sender
      (merge verifier-data {
        verifications-count: (+ (get verifications-count verifier-data) u1)
      })
    )
    (ok true)
  )
)

;; Disburse funds to beneficiary
(define-public (disburse-funds (beneficiary-id uint))
  (let
    (
      (beneficiary (unwrap! (map-get? beneficiaries beneficiary-id) err-not-found))
      (disaster (unwrap! (map-get? disasters (get disaster-id beneficiary)) err-not-found))
      (available-funds (default-to u0 (map-get? disaster-funds (get disaster-id beneficiary))))
    )
    (asserts! (get verified beneficiary) err-not-verified)
    (asserts! (not (get disbursed beneficiary)) err-already-disbursed)
    (asserts! (>= available-funds (get allocation-amount beneficiary)) err-insufficient-funds)
    
    ;; Transfer funds to beneficiary
    (try! (as-contract (stx-transfer? (get allocation-amount beneficiary) tx-sender (get address beneficiary))))
    
    ;; Update beneficiary
    (map-set beneficiaries beneficiary-id
      (merge beneficiary {
        disbursed: true,
        disbursed-at: (some block-height)
      })
    )
    
    ;; Update disaster stats
    (map-set disasters (get disaster-id beneficiary)
      (merge disaster {
        distributed-amount: (+ (get distributed-amount disaster) (get allocation-amount beneficiary))
      })
    )
    
    ;; Update disaster funds
    (map-set disaster-funds (get disaster-id beneficiary)
      (- available-funds (get allocation-amount beneficiary))
    )
    
    (var-set total-funds-distributed (+ (var-get total-funds-distributed) (get allocation-amount beneficiary)))
    (ok true)
  )
)

;; Close disaster event
(define-public (close-disaster (disaster-id uint))
  (let
    ((disaster (unwrap! (map-get? disasters disaster-id) err-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set disasters disaster-id
      (merge disaster { status: status-closed })
    )
    (ok true)
  )
)

;; Read-Only Functions

(define-read-only (get-disaster (disaster-id uint))
  (ok (unwrap! (map-get? disasters disaster-id) err-not-found))
)

(define-read-only (get-beneficiary (beneficiary-id uint))
  (ok (unwrap! (map-get? beneficiaries beneficiary-id) err-not-found))
)

(define-read-only (get-disaster-beneficiaries (disaster-id uint))
  (ok (default-to (list) (map-get? disaster-beneficiaries disaster-id)))
)

(define-read-only (get-disaster-funds (disaster-id uint))
  (ok (default-to u0 (map-get? disaster-funds disaster-id)))
)

(define-read-only (is-authorized-verifier (verifier principal))
  (match (map-get? authorized-verifiers verifier)
    data (ok (get active data))
    (ok false)
  )
)

(define-read-only (get-platform-stats)
  (ok {
    total-disasters: (var-get disaster-nonce),
    total-beneficiaries: (var-get beneficiary-nonce),
    total-distributed: (var-get total-funds-distributed)
  })
)
