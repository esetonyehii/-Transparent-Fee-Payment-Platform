;; ClearPay - Transparent Fee Payment Platform
;; A smart contract for transparent payment processing with clear fee breakdown

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INSUFFICIENT-BALANCE (err u101))
(define-constant ERR-INVALID-AMOUNT (err u102))
(define-constant ERR-PAYMENT-NOT-FOUND (err u103))
(define-constant ERR-PAYMENT-ALREADY-PROCESSED (err u104))
(define-constant ERR-INVALID-RECIPIENT (err u105))

;; Contract owner
(define-constant CONTRACT-OWNER tx-sender)

;; Fee structure (in basis points, 1 basis point = 0.01%)
(define-data-var base-fee-rate uint u250)  ;; 2.5%
(define-data-var processing-fee uint u1000000)  ;; 1 STX flat processing fee
(define-data-var network-fee uint u500000)  ;; 0.5 STX network fee

;; Payment tracking
(define-data-var payment-nonce uint u0)

;; Payment status enum
(define-constant PAYMENT-PENDING u0)
(define-constant PAYMENT-COMPLETED u1)
(define-constant PAYMENT-CANCELLED u2)

;; Data structures
(define-map payments
  uint  ;; payment-id
  {
    sender: principal,
    recipient: principal,
    amount: uint,
    base-fee: uint,
    processing-fee: uint,
    network-fee: uint,
    total-fee: uint,
    total-amount: uint,
    status: uint,
    timestamp: uint,
    description: (string-ascii 256)
  }
)

(define-map user-balances principal uint)

;; Read-only functions for fee calculation

;; Calculate base fee (percentage of amount)
(define-read-only (calculate-base-fee (amount uint))
  (/ (* amount (var-get base-fee-rate)) u10000)
)

;; Calculate total fees for a payment
(define-read-only (calculate-total-fees (amount uint))
  (let (
    (base-fee (calculate-base-fee amount))
    (proc-fee (var-get processing-fee))
    (net-fee (var-get network-fee))
  )
  {
    base-fee: base-fee,
    processing-fee: proc-fee,
    network-fee: net-fee,
    total-fee: (+ base-fee proc-fee net-fee),
    amount: amount,
    total-amount: (+ amount base-fee proc-fee net-fee)
  })
)

;; Get fee breakdown for transparency
(define-read-only (get-fee-breakdown (amount uint))
  (let (
    (fees (calculate-total-fees amount))
  )
  {
    amount: amount,
    base-fee-rate: (var-get base-fee-rate),
    base-fee: (get base-fee fees),
    processing-fee: (get processing-fee fees),
    network-fee: (get network-fee fees),
    total-fees: (get total-fee fees),
    total-to-pay: (get total-amount fees),
    fee-percentage: (if (> amount u0) 
      (/ (* (get total-fee fees) u10000) amount)
      u0)
  })
)

;; Get user balance
(define-read-only (get-balance (user principal))
  (default-to u0 (map-get? user-balances user))
)

;; Get payment details
(define-read-only (get-payment (payment-id uint))
  (map-get? payments payment-id)
)

;; Get current fee rates
(define-read-only (get-fee-rates)
  {
    base-fee-rate: (var-get base-fee-rate),
    processing-fee: (var-get processing-fee),
    network-fee: (var-get network-fee)
  }
)

;; Public functions

;; Deposit funds to user balance
(define-public (deposit (amount uint))
  (begin
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (map-set user-balances tx-sender 
      (+ (get-balance tx-sender) amount))
    (ok amount)
  )
)

;; Create a new payment with transparent fee calculation
(define-public (create-payment (recipient principal) (amount uint) (description (string-ascii 256)))
  (let (
    (payment-id (+ (var-get payment-nonce) u1))
    (fees (calculate-total-fees amount))
    (sender-balance (get-balance tx-sender))
  )
  (begin
    ;; Validation checks
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (not (is-eq tx-sender recipient)) ERR-INVALID-RECIPIENT)
    (asserts! (>= sender-balance (get total-amount fees)) ERR-INSUFFICIENT-BALANCE)
    
    ;; Create payment record
    (map-set payments payment-id
      {
        sender: tx-sender,
        recipient: recipient,
        amount: amount,
        base-fee: (get base-fee fees),
        processing-fee: (get processing-fee fees),
        network-fee: (get network-fee fees),
        total-fee: (get total-fee fees),
        total-amount: (get total-amount fees),
        status: PAYMENT-PENDING,
        timestamp: stacks-block-height,
        description: description
      }
    )
    
    ;; Update payment nonce
    (var-set payment-nonce payment-id)
    
    ;; Return payment details for transparency
    (ok {
      payment-id: payment-id,
      amount: amount,
      fees: fees,
      status: "pending"
    })
  ))
)

;; Process a pending payment
(define-public (process-payment (payment-id uint))
  (let (
    (payment-data (unwrap! (get-payment payment-id) ERR-PAYMENT-NOT-FOUND))
    (sender (get sender payment-data))
    (recipient (get recipient payment-data))
    (amount (get amount payment-data))
    (total-amount (get total-amount payment-data))
    (total-fee (get total-fee payment-data))
  )
  (begin
    ;; Check authorization
    (asserts! (is-eq tx-sender sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status payment-data) PAYMENT-PENDING) ERR-PAYMENT-ALREADY-PROCESSED)
    (asserts! (>= (get-balance sender) total-amount) ERR-INSUFFICIENT-BALANCE)
    
    ;; Process the payment
    ;; Deduct total amount from sender
    (map-set user-balances sender (- (get-balance sender) total-amount))
    
    ;; Add amount to recipient
    (map-set user-balances recipient (+ (get-balance recipient) amount))
    
    ;; Fees go to contract (platform revenue)
    
    ;; Update payment status
    (map-set payments payment-id
      (merge payment-data { status: PAYMENT-COMPLETED })
    )
    
    (ok {
      payment-id: payment-id,
      amount-transferred: amount,
      fees-charged: total-fee,
      status: "completed"
    })
  ))
)

;; Cancel a pending payment
(define-public (cancel-payment (payment-id uint))
  (let (
    (payment-data (unwrap! (get-payment payment-id) ERR-PAYMENT-NOT-FOUND))
    (sender (get sender payment-data))
  )
  (begin
    (asserts! (is-eq tx-sender sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status payment-data) PAYMENT-PENDING) ERR-PAYMENT-ALREADY-PROCESSED)
    
    ;; Update payment status to cancelled
    (map-set payments payment-id
      (merge payment-data { status: PAYMENT-CANCELLED })
    )
    
    (ok { payment-id: payment-id, status: "cancelled" })
  ))
)

;; Withdraw funds from balance
(define-public (withdraw (amount uint))
  (let (
    (user-balance (get-balance tx-sender))
  )
  (begin
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (>= user-balance amount) ERR-INSUFFICIENT-BALANCE)
    
    ;; Update balance
    (map-set user-balances tx-sender (- user-balance amount))
    
    ;; Transfer STX to user
    (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
    
    (ok amount)
  ))
)

;; Admin functions (only contract owner)

;; Update fee rates
(define-public (update-base-fee-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= new-rate u1000) ERR-INVALID-AMOUNT)  ;; Max 10%
    (var-set base-fee-rate new-rate)
    (ok new-rate)
  )
)

(define-public (update-processing-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set processing-fee new-fee)
    (ok new-fee)
  )
)

(define-public (update-network-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set network-fee new-fee)
    (ok new-fee)
  )
)

;; Get platform revenue (total fees collected)
(define-read-only (get-platform-revenue)
  (get-balance (as-contract tx-sender))
)

;; Utility function to get payment history for a user
(define-read-only (get-user-payment-count (user principal))
  ;; This would need to be implemented with a separate tracking mechanism
  ;; For now, return the current nonce as reference
  (var-get payment-nonce)
)