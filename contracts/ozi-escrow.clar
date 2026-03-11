;; OZI Escrow Contract (STX Native)
;; Clarity 2 (Stacks 2.1+)
;;
;; This contract holds STX funds in escrow for OZI marketplace jobs.
;; The Client creates and funds the escrow in a single transaction.
;; The OZI platform orchestrates release/dispute via server-side calls.

;; Principal Constants
(define-constant PLATFORM-PRINCIPAL 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM)
(define-constant FEE-WALLET 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM)

;; Fee basis points: 1200 = 12%
(define-constant FEE-BPS u1200)
(define-constant BPS-DENOMINATOR u10000)

;; Error Codes
(define-constant ERR-NOT-AUTHORIZED         (err u100))
(define-constant ERR-JOB-NOT-FOUND          (err u101))
(define-constant ERR-JOB-ALREADY-EXISTS     (err u102))
(define-constant ERR-INVALID-STATUS         (err u103))
(define-constant ERR-FUNDS-FROZEN           (err u104))
(define-constant ERR-INSUFFICIENT-AMOUNT    (err u105))
(define-constant ERR-TRANSFER-FAILED        (err u106))
(define-constant ERR-INVALID-RESOLUTION     (err u107))
(define-constant ERR-SAME-PARTIES           (err u108))

;; Escrow Status Constants
;; u1 = funded    (STX confirmed received by contract)
;; u2 = released  (funds sent to artisan + platform)
;; u3 = disputed  (frozen - awaiting platform resolution)
;; u4 = refunded  (returned to client)

;; Data Maps
(define-map escrows
  { job-id: uint }
  {
    client:           principal,
    artisan:          principal,
    amount:           uint,       ;; Total STX amount (in micro-STX)
    artisan-amount:   uint,       ;; 88% of amount
    fee-amount:       uint,       ;; 12% of amount
    status:           uint,       ;; 1=funded, 2=released, 3=disputed, 4=refunded
    client-confirmed: bool,
    artisan-confirmed: bool,
    block-created:    uint,
  }
)

(define-data-var total-escrow-count uint u0)
(define-data-var total-volume-locked uint u0)

;; Read-Only Functions
(define-read-only (get-escrow (job-id uint))
  (map-get? escrows { job-id: job-id })
)

(define-read-only (get-escrow-status (job-id uint))
  (match (map-get? escrows { job-id: job-id })
    escrow (ok (get status escrow))
    ERR-JOB-NOT-FOUND
  )
)

(define-read-only (get-platform-principal)
  PLATFORM-PRINCIPAL
)

(define-read-only (get-total-escrow-count)
  (var-get total-escrow-count)
)

;; Private Helpers
(define-private (calculate-fee (amount uint))
  (/ (* amount FEE-BPS) BPS-DENOMINATOR)
)

(define-private (is-platform-caller)
  (is-eq contract-caller PLATFORM-PRINCIPAL)
)

;; Public Functions

;; create-escrow (Client calls this)
(define-public (create-escrow
    (job-id uint)
    (artisan principal)
    (amount uint)
  )
  (begin
    ;; Validate parties are different
    (asserts! (not (is-eq tx-sender artisan)) ERR-SAME-PARTIES)

    ;; Validate amount > 0
    (asserts! (> amount u0) ERR-INSUFFICIENT-AMOUNT)

    ;; Ensure job ID not already used
    (asserts! (is-none (map-get? escrows { job-id: job-id })) ERR-JOB-ALREADY-EXISTS)

    ;; Transfer STX from client to this contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))

    (let
      (
        (fee (calculate-fee amount))
        (artisan-cut (- amount fee))
      )
      ;; Store escrow record
      (map-set escrows
        { job-id: job-id }
        {
          client:            tx-sender,
          artisan:           artisan,
          amount:            amount,
          artisan-amount:    artisan-cut,
          fee-amount:        fee,
          status:            u1,
          client-confirmed:  false,
          artisan-confirmed: false,
          block-created:     block-height,
        }
      )
      ;; Increment counter
      (var-set total-escrow-count (+ (var-get total-escrow-count) u1))
      (var-set total-volume-locked (+ (var-get total-volume-locked) amount))

      (ok { job-id: job-id, artisan-amount: artisan-cut, fee-amount: fee })
    )
  )
)

;; confirm-completion
(define-public (confirm-completion (job-id uint))
  (let
    (
      (escrow (unwrap! (map-get? escrows { job-id: job-id }) ERR-JOB-NOT-FOUND))
    )
    (asserts! (is-eq (get status escrow) u1) ERR-INVALID-STATUS)
    (asserts!
      (or (is-eq tx-sender (get client escrow))
          (is-eq tx-sender (get artisan escrow)))
      ERR-NOT-AUTHORIZED
    )

    (if (is-eq tx-sender (get client escrow))
      (map-set escrows { job-id: job-id }
        (merge escrow { client-confirmed: true })
      )
      (map-set escrows { job-id: job-id }
        (merge escrow { artisan-confirmed: true })
      )
    )

    (ok { job-id: job-id, confirmed-by: tx-sender })
  )
)

;; release-funds (Platform only)
(define-public (release-funds
    (job-id uint)
  )
  (let
    (
      (escrow (unwrap! (map-get? escrows { job-id: job-id }) ERR-JOB-NOT-FOUND))
    )
    (asserts! (is-platform-caller) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status escrow) u1) ERR-INVALID-STATUS)

    ;; Transfer artisan share
    (try! (as-contract (stx-transfer?
      (get artisan-amount escrow)
      tx-sender
      (get artisan escrow)
    )))

    ;; Transfer platform fee
    (try! (as-contract (stx-transfer?
      (get fee-amount escrow)
      tx-sender
      FEE-WALLET
    )))

    ;; Update status
    (map-set escrows { job-id: job-id }
      (merge escrow { status: u2 })
    )

    (ok {
      job-id:         job-id,
      artisan:        (get artisan escrow),
      artisan-amount: (get artisan-amount escrow),
      fee-amount:     (get fee-amount escrow),
    })
  )
)

;; raise-dispute
(define-public (raise-dispute (job-id uint))
  (let
    (
      (escrow (unwrap! (map-get? escrows { job-id: job-id }) ERR-JOB-NOT-FOUND))
    )
    (asserts! (is-eq (get status escrow) u1) ERR-INVALID-STATUS)
    (asserts!
      (or (is-eq tx-sender (get client escrow))
          (is-eq tx-sender (get artisan escrow)))
      ERR-NOT-AUTHORIZED
    )

    (map-set escrows { job-id: job-id }
      (merge escrow { status: u3 })
    )
    (ok { job-id: job-id, status: u3, raised-by: tx-sender })
  )
)

;; resolve-dispute
(define-public (resolve-dispute
    (job-id uint)
    (resolution uint)
    (artisan-split-bps uint)
  )
  (let
    (
      (escrow (unwrap! (map-get? escrows { job-id: job-id }) ERR-JOB-NOT-FOUND))
    )
    (asserts! (is-platform-caller) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status escrow) u3) ERR-INVALID-STATUS)
    (asserts! (or (is-eq resolution u0) (is-eq resolution u1) (is-eq resolution u2))
      ERR-INVALID-RESOLUTION)
    (asserts! (<= artisan-split-bps u10000) ERR-INVALID-RESOLUTION)

    (if (is-eq resolution u0)
      ;; ARTISAN WINS
      (begin
        (try! (as-contract (stx-transfer?
          (get artisan-amount escrow) tx-sender (get artisan escrow)
        )))
        (try! (as-contract (stx-transfer?
          (get fee-amount escrow) tx-sender FEE-WALLET
        )))
        (map-set escrows { job-id: job-id } (merge escrow { status: u2 }))
        (ok { job-id: job-id, resolution: u0 })
      )
      (if (is-eq resolution u1)
        ;; CLIENT WINS
        (begin
          (try! (as-contract (stx-transfer?
            (get amount escrow) tx-sender (get client escrow)
          )))
          (map-set escrows { job-id: job-id } (merge escrow { status: u4 }))
          (ok { job-id: job-id, resolution: u1 })
        )
        ;; SPLIT
        (let
          (
            (artisan-split (/ (* (get artisan-amount escrow) artisan-split-bps) u10000))
            (client-split  (- (get artisan-amount escrow) artisan-split))
          )
          (try! (as-contract (stx-transfer?
            artisan-split tx-sender (get artisan escrow)
          )))
          (try! (as-contract (stx-transfer?
            client-split tx-sender (get client escrow)
          )))
          (try! (as-contract (stx-transfer?
            (get fee-amount escrow) tx-sender FEE-WALLET
          )))
          (map-set escrows { job-id: job-id } (merge escrow { status: u2 }))
          (ok { job-id: job-id, resolution: u2, artisan-split: artisan-split, client-split: client-split })
        )
      )
    )
  )
)

;; emergency-refund
(define-public (emergency-refund
    (job-id uint)
  )
  (let
    (
      (escrow (unwrap! (map-get? escrows { job-id: job-id }) ERR-JOB-NOT-FOUND))
    )
    (asserts! (is-platform-caller) ERR-NOT-AUTHORIZED)
    (asserts!
      (or (is-eq (get status escrow) u1) (is-eq (get status escrow) u3))
      ERR-INVALID-STATUS
    )

    (try! (as-contract (stx-transfer?
      (get amount escrow) tx-sender (get client escrow)
    )))

    (map-set escrows { job-id: job-id } (merge escrow { status: u4 }))
    (ok { job-id: job-id, refunded-to: (get client escrow), amount: (get amount escrow) })
  )
)
