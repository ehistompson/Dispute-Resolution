;; Dispute Resolution Smart Contract
;; A decentralized system for handling disputes with arbitration

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-already-resolved (err u105))
(define-constant err-not-arbitrator (err u106))

;; Data Variables
(define-data-var dispute-counter uint u0)
(define-data-var arbitrator-fee uint u1000000) ;; 1 STX in microSTX
(define-data-var timestamp-counter uint u0)

;; Data Maps
(define-map disputes
  { dispute-id: uint }
  {
    plaintiff: principal,
    defendant: principal,
    arbitrator: (optional principal),
    amount: uint,
    description: (string-ascii 500),
    status: (string-ascii 20), ;; "open", "assigned", "resolved", "cancelled"
    resolution: (optional (string-ascii 500)),
    winner: (optional principal),
    created-at: uint
  }
)

(define-map arbitrators
  { arbitrator: principal }
  {
    reputation-score: uint,
    cases-resolved: uint,
    is-active: bool,
    fee: uint
  }
)

(define-map escrow
  { dispute-id: uint }
  {
    amount: uint,
    deposited-by: principal,
    is-released: bool
  }
)

;; Public Functions

;; Register as an arbitrator
(define-public (register-arbitrator (fee uint))
  (begin
    (map-set arbitrators
      { arbitrator: tx-sender }
      {
        reputation-score: u0,
        cases-resolved: u0,
        is-active: true,
        fee: fee
      }
    )
    (ok true)
  )
)

;; Create a new dispute
(define-public (create-dispute 
  (defendant principal) 
  (amount uint) 
  (description (string-ascii 500)))
  (let
    (
      (dispute-id (+ (var-get dispute-counter) u1))
    )
    (begin
      ;; Transfer funds to escrow
      (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
      
      ;; Create dispute record
      (map-set disputes
        { dispute-id: dispute-id }
        {
          plaintiff: tx-sender,
          defendant: defendant,
          arbitrator: none,
          amount: amount,
          description: description,
          status: "open",
          resolution: none,
          winner: none,
          created-at: (var-get timestamp-counter)
        }
      )
      
      ;; Store escrow information
      (map-set escrow
        { dispute-id: dispute-id }
        {
          amount: amount,
          deposited-by: tx-sender,
          is-released: false
        }
      )
      
      ;; Increment counters
      (var-set dispute-counter dispute-id)
      (var-set timestamp-counter (+ (var-get timestamp-counter) u1))
      (ok dispute-id)
    )
  )
)

;; Assign arbitrator to dispute
(define-public (assign-arbitrator (dispute-id uint) (arbitrator principal))
  (let
    (
      (dispute (unwrap! (map-get? disputes { dispute-id: dispute-id }) err-not-found))
      (arbitrator-info (unwrap! (map-get? arbitrators { arbitrator: arbitrator }) err-not-found))
    )
    (begin
      ;; Check if dispute is open
      (asserts! (is-eq (get status dispute) "open") err-invalid-status)
      
      ;; Check if caller is plaintiff or defendant
      (asserts! (or (is-eq tx-sender (get plaintiff dispute))
                    (is-eq tx-sender (get defendant dispute))) err-unauthorized)
      
      ;; Check if arbitrator is active
      (asserts! (get is-active arbitrator-info) err-unauthorized)
      
      ;; Update dispute with arbitrator
      (map-set disputes
        { dispute-id: dispute-id }
        (merge dispute {
          arbitrator: (some arbitrator),
          status: "assigned"
        })
      )
      (ok true)
    )
  )
)

;; Resolve dispute (only by assigned arbitrator)
(define-public (resolve-dispute 
  (dispute-id uint) 
  (winner principal) 
  (resolution (string-ascii 500)))
  (let
    (
      (dispute (unwrap! (map-get? disputes { dispute-id: dispute-id }) err-not-found))
      (escrow-info (unwrap! (map-get? escrow { dispute-id: dispute-id }) err-not-found))
      (arbitrator-info (unwrap! (map-get? arbitrators { arbitrator: tx-sender }) err-not-found))
    )
    (begin
      ;; Check if caller is the assigned arbitrator
      (asserts! (is-eq (some tx-sender) (get arbitrator dispute)) err-not-arbitrator)
      
      ;; Check if dispute is assigned and not resolved
      (asserts! (is-eq (get status dispute) "assigned") err-invalid-status)
      
      ;; Check if winner is either plaintiff or defendant
      (asserts! (or (is-eq winner (get plaintiff dispute))
                    (is-eq winner (get defendant dispute))) err-unauthorized)
      
      ;; Update dispute as resolved
      (map-set disputes
        { dispute-id: dispute-id }
        (merge dispute {
          status: "resolved",
          resolution: (some resolution),
          winner: (some winner)
        })
      )
      
      ;; Release funds to winner
      (try! (as-contract (stx-transfer? (get amount escrow-info) tx-sender winner)))
      
      ;; Pay arbitrator fee
      (try! (as-contract (stx-transfer? (get fee arbitrator-info) tx-sender tx-sender)))
      
      ;; Mark escrow as released
      (map-set escrow
        { dispute-id: dispute-id }
        (merge escrow-info { is-released: true })
      )
      
      ;; Update arbitrator stats
      (map-set arbitrators
        { arbitrator: tx-sender }
        (merge arbitrator-info {
          cases-resolved: (+ (get cases-resolved arbitrator-info) u1),
          reputation-score: (+ (get reputation-score arbitrator-info) u1)
        })
      )
      
      (ok true)
    )
  )
)

;; Cancel dispute (only by plaintiff before arbitrator assignment)
(define-public (cancel-dispute (dispute-id uint))
  (let
    (
      (dispute (unwrap! (map-get? disputes { dispute-id: dispute-id }) err-not-found))
      (escrow-info (unwrap! (map-get? escrow { dispute-id: dispute-id }) err-not-found))
    )
    (begin
      ;; Check if caller is plaintiff
      (asserts! (is-eq tx-sender (get plaintiff dispute)) err-unauthorized)
      
      ;; Check if dispute is still open
      (asserts! (is-eq (get status dispute) "open") err-invalid-status)
      
      ;; Update dispute status
      (map-set disputes
        { dispute-id: dispute-id }
        (merge dispute { status: "cancelled" })
      )
      
      ;; Refund the plaintiff
      (try! (as-contract (stx-transfer? (get amount escrow-info) tx-sender (get plaintiff dispute))))
      
      ;; Mark escrow as released
      (map-set escrow
        { dispute-id: dispute-id }
        (merge escrow-info { is-released: true })
      )
      
      (ok true)
    )
  )
)

;; Deactivate arbitrator
(define-public (deactivate-arbitrator)
  (let
    (
      (arbitrator-info (unwrap! (map-get? arbitrators { arbitrator: tx-sender }) err-not-found))
    )
    (begin
      (map-set arbitrators
        { arbitrator: tx-sender }
        (merge arbitrator-info { is-active: false })
      )
      (ok true)
    )
  )
)

;; Update arbitrator fee
(define-public (update-arbitrator-fee (new-fee uint))
  (let
    (
      (arbitrator-info (unwrap! (map-get? arbitrators { arbitrator: tx-sender }) err-not-found))
    )
    (begin
      (asserts! (get is-active arbitrator-info) err-unauthorized)
      (map-set arbitrators
        { arbitrator: tx-sender }
        (merge arbitrator-info { fee: new-fee })
      )
      (ok true)
    )
  )
)

;; Read-only functions

;; Get dispute details
(define-read-only (get-dispute (dispute-id uint))
  (map-get? disputes { dispute-id: dispute-id })
)

;; Get arbitrator info
(define-read-only (get-arbitrator (arbitrator principal))
  (map-get? arbitrators { arbitrator: arbitrator })
)

;; Get escrow info
(define-read-only (get-escrow (dispute-id uint))
  (map-get? escrow { dispute-id: dispute-id })
)

;; Get current timestamp counter
(define-read-only (get-timestamp-counter)
  (var-get timestamp-counter)
)

;; Get current dispute counter
(define-read-only (get-dispute-counter)
  (var-get dispute-counter)
)

;; Get arbitrator fee setting
(define-read-only (get-arbitrator-fee)
  (var-get arbitrator-fee)
)

;; Check if address is registered arbitrator
(define-read-only (is-arbitrator (address principal))
  (match (map-get? arbitrators { arbitrator: address })
    arbitrator-info (get is-active arbitrator-info)
    false
  )
)

;; Get dispute status
(define-read-only (get-dispute-status (dispute-id uint))
  (match (map-get? disputes { dispute-id: dispute-id })
    dispute (some (get status dispute))
    none
  )
)