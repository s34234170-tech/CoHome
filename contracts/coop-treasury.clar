;; title: coop-treasury
;; version:
;; summary:
;; description:
;; CoHome Coop Treasury Contract
;; Manages share tokens, payments, escrow funds, and financial operations

;; ===== CONSTANTS =====
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_INSUFFICIENT_BALANCE (err u201))
(define-constant ERR_PROPERTY_NOT_FOUND (err u202))
(define-constant ERR_MEMBER_NOT_FOUND (err u203))
(define-constant ERR_INVALID_AMOUNT (err u204))
(define-constant ERR_PAYMENT_OVERDUE (err u205))
(define-constant ERR_ESCROW_NOT_FOUND (err u206))
(define-constant ERR_ESCROW_ALREADY_RELEASED (err u207))
(define-constant ERR_INSUFFICIENT_ESCROW (err u208))
(define-constant ERR_TRANSFER_FAILED (err u209))
(define-constant ERR_INVALID_PARAMETERS (err u210))

;; Token and payment constants
(define-constant COOP_TOKEN_DECIMALS u6)
(define-constant MAX_TOKEN_SUPPLY u1000000000000) ;; 1 billion tokens with 6 decimals
(define-constant PAYMENT_GRACE_PERIOD_BLOCKS u432) ;; ~3 days (144 blocks per day)
(define-constant LATE_PAYMENT_PENALTY_RATE u5) ;; 5% penalty

;; ===== DATA VARIABLES =====
(define-data-var total-coop-supply uint u0)
(define-data-var payment-counter uint u0)
(define-data-var escrow-counter uint u0)
(define-data-var dividend-counter uint u0)

;; ===== DATA MAPS =====

;; COOP token balances
(define-map coop-balances
  principal
  uint
)

;; Property share allocations (how many tokens represent ownership in each property)
(define-map property-share-allocations
  uint ;; property-id
  {
    total-tokens-issued: uint,
    tokens-per-share: uint,
    monthly-payment-total: uint,
    maintenance-fund-balance: uint,
    reserve-fund-balance: uint,
    last-dividend-distribution: uint
  }
)

;; Member token holdings per property
(define-map member-token-holdings
  { member-principal: principal, property-id: uint }
  {
    token-balance: uint,
    shares-represented: uint,
    last-payment-block: uint,
    total-payments-made: uint,
    outstanding-balance: uint,
    is-current: bool
  }
)

;; Payment records
(define-map payment-records
  uint ;; payment-id
  {
    property-id: uint,
    payer: principal,
    amount: uint,
    payment-type: (string-ascii 20), ;; "monthly", "special", "penalty", "maintenance"
    payment-date: uint,
    due-date: uint,
    is-late: bool,
    penalty-amount: uint
  }
)

;; Property payment schedules
(define-map property-payment-schedules
  uint ;; property-id
  {
    monthly-due-date: uint, ;; Block height when payments are due
    payment-interval: uint, ;; Blocks between payments (typically 30 days)
    next-payment-due: uint,
    total-collected-this-period: uint,
    total-outstanding: uint
  }
)

;; Escrow accounts for maintenance and special projects
(define-map escrow-accounts
  uint ;; escrow-id
  {
    property-id: uint,
    purpose: (string-ascii 100),
    target-amount: uint,
    current-balance: uint,
    created-at: uint,
    release-conditions: (string-ascii 200),
    is-active: bool,
    is-released: bool,
    released-to: (optional principal),
    released-at: (optional uint)
  }
)

;; Property escrow accounts list
(define-map property-escrows
  uint ;; property-id
  (list 20 uint) ;; List of escrow-ids
)

;; Dividend distributions
(define-map dividend-distributions
  uint ;; dividend-id
  {
    property-id: uint,
    total-amount: uint,
    amount-per-token: uint,
    distribution-date: uint,
    snapshot-block: uint,
    is-active: bool,
    total-claimed: uint
  }
)

;; Individual dividend claims
(define-map dividend-claims
  { dividend-id: uint, claimant: principal }
  {
    amount-claimed: uint,
    claimed-at: uint
  }
)

;; Monthly budget allocations
(define-map property-budgets
  uint ;; property-id
  {
    mortgage-payment: uint,
    maintenance-allocation: uint,
    insurance-payment: uint,
    utilities-estimate: uint,
    management-fee: uint,
    reserve-allocation: uint,
    total-monthly-budget: uint,
    last-updated: uint
  }
)

;; Financial reports
(define-map financial-reports
  { property-id: uint, reporting-period: uint }
  {
    total-income: uint,
    total-expenses: uint,
    maintenance-spent: uint,
    reserve-additions: uint,
    outstanding-amounts: uint,
    net-income: uint,
    generated-at: uint
  }
)

;; ===== PUBLIC FUNCTIONS =====

;; Initialize property treasury and token allocation
(define-public (initialize-property-treasury
  (property-id uint)
  (total-shares uint)
  (tokens-per-share uint)
  (monthly-payment-per-share uint)
)
  (let
    (
      (total-tokens-to-issue (* total-shares tokens-per-share))
      (total-monthly-payment (* total-shares monthly-payment-per-share))
    )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (> total-shares u0) ERR_INVALID_PARAMETERS)
    (asserts! (> tokens-per-share u0) ERR_INVALID_PARAMETERS)
    (asserts! (is-none (map-get? property-share-allocations property-id)) ERR_INVALID_PARAMETERS)
    
    ;; Create property share allocation
    (map-set property-share-allocations
      property-id
      {
        total-tokens-issued: u0,
        tokens-per-share: tokens-per-share,
        monthly-payment-total: total-monthly-payment,
        maintenance-fund-balance: u0,
        reserve-fund-balance: u0,
        last-dividend-distribution: u0
      }
    )
    
    ;; Initialize payment schedule
    (map-set property-payment-schedules
      property-id
      {
        monthly-due-date: (+ stacks-block-height u4320), ;; First payment due in 30 days
        payment-interval: u4320, ;; 30 days
        next-payment-due: (+ stacks-block-height u4320),
        total-collected-this-period: u0,
        total-outstanding: u0
      }
    )
    
    ;; Initialize empty escrow list
    (map-set property-escrows property-id (list))
    
    (ok property-id)
  )
)

;; Purchase shares and receive COOP tokens
(define-public (purchase-shares
  (property-id uint)
  (shares-to-purchase uint)
  (payment-amount uint)
)
  (let
    (
      (property-allocation (unwrap! (map-get? property-share-allocations property-id) ERR_PROPERTY_NOT_FOUND))
      (tokens-per-share (get tokens-per-share property-allocation))
      (tokens-to-mint (* shares-to-purchase tokens-per-share))
      (current-balance (default-to u0 (map-get? coop-balances tx-sender)))
      (existing-holdings (map-get? member-token-holdings { member-principal: tx-sender, property-id: property-id }))
    )
    (asserts! (> shares-to-purchase u0) ERR_INVALID_PARAMETERS)
    (asserts! (>= payment-amount (* shares-to-purchase (/ (get monthly-payment-total property-allocation) (/ (get total-tokens-issued property-allocation) tokens-per-share)))) ERR_INVALID_AMOUNT)
    
    ;; Mint COOP tokens
    (map-set coop-balances tx-sender (+ current-balance tokens-to-mint))
    (var-set total-coop-supply (+ (var-get total-coop-supply) tokens-to-mint))
    
    ;; Update property allocation
    (map-set property-share-allocations
      property-id
      (merge property-allocation
        { total-tokens-issued: (+ (get total-tokens-issued property-allocation) tokens-to-mint) }
      )
    )
    
    ;; Create or update member holdings
    (match existing-holdings
      current-holdings
      ;; Update existing holdings
      (map-set member-token-holdings
        { member-principal: tx-sender, property-id: property-id }
        (merge current-holdings
          {
            token-balance: (+ (get token-balance current-holdings) tokens-to-mint),
            shares-represented: (+ (get shares-represented current-holdings) shares-to-purchase)
          }
        )
      )
      ;; Create new holdings
      (map-set member-token-holdings
        { member-principal: tx-sender, property-id: property-id }
        {
          token-balance: tokens-to-mint,
          shares-represented: shares-to-purchase,
          last-payment-block: stacks-block-height,
          total-payments-made: u0,
          outstanding-balance: u0,
          is-current: true
        }
      )
    )
    
    (ok tokens-to-mint)
  )
)

;; Make monthly payment
(define-public (make-payment
  (property-id uint)
  (payment-amount uint)
)
  (let
    (
      (property-allocation (unwrap! (map-get? property-share-allocations property-id) ERR_PROPERTY_NOT_FOUND))
      (member-holdings (unwrap! (map-get? member-token-holdings { member-principal: tx-sender, property-id: property-id }) ERR_MEMBER_NOT_FOUND))
      (payment-schedule (unwrap! (map-get? property-payment-schedules property-id) ERR_PROPERTY_NOT_FOUND))
      (new-payment-id (+ (var-get payment-counter) u1))
      (due-date (get next-payment-due payment-schedule))
      (is-late (> stacks-block-height (+ due-date PAYMENT_GRACE_PERIOD_BLOCKS)))
      (penalty-amount (if is-late (/ (* payment-amount LATE_PAYMENT_PENALTY_RATE) u100) u0))
    )
    (asserts! (> payment-amount u0) ERR_INVALID_AMOUNT)
    
    ;; Record payment
    (map-set payment-records
      new-payment-id
      {
        property-id: property-id,
        payer: tx-sender,
        amount: payment-amount,
        payment-type: "monthly",
        payment-date: stacks-block-height,
        due-date: due-date,
        is-late: is-late,
        penalty-amount: penalty-amount
      }
    )
    
    ;; Update member holdings
    (map-set member-token-holdings
      { member-principal: tx-sender, property-id: property-id }
      (merge member-holdings
        {
          last-payment-block: stacks-block-height,
          total-payments-made: (+ (get total-payments-made member-holdings) payment-amount),
          outstanding-balance: (if (>= payment-amount (get outstanding-balance member-holdings))
            u0
            (- (get outstanding-balance member-holdings) payment-amount)
          ),
          is-current: (not is-late)
        }
      )
    )
    
    ;; Update payment schedule
    (map-set property-payment-schedules
      property-id
      (merge payment-schedule
        {
          total-collected-this-period: (+ (get total-collected-this-period payment-schedule) payment-amount),
          next-payment-due: (if (>= stacks-block-height due-date)
            (+ due-date (get payment-interval payment-schedule))
            due-date
          )
        }
      )
    )
    
    (var-set payment-counter new-payment-id)
    (ok new-payment-id)
  )
)

;; Create escrow account for maintenance or special projects
(define-public (create-escrow
  (property-id uint)
  (purpose (string-ascii 100))
  (target-amount uint)
  (release-conditions (string-ascii 200))
)
  (let
    (
      (property-allocation (unwrap! (map-get? property-share-allocations property-id) ERR_PROPERTY_NOT_FOUND))
      (new-escrow-id (+ (var-get escrow-counter) u1))
      (current-escrows (default-to (list) (map-get? property-escrows property-id)))
    )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (> target-amount u0) ERR_INVALID_PARAMETERS)
    (asserts! (> (len purpose) u0) ERR_INVALID_PARAMETERS)
    
    ;; Create escrow account
    (map-set escrow-accounts
      new-escrow-id
      {
        property-id: property-id,
        purpose: purpose,
        target-amount: target-amount,
        current-balance: u0,
        created-at: stacks-block-height,
        release-conditions: release-conditions,
        is-active: true,
        is-released: false,
        released-to: none,
        released-at: none
      }
    )
    
    ;; Add to property escrows list
    (map-set property-escrows
      property-id
      (unwrap-panic (as-max-len? (append current-escrows new-escrow-id) u20))
    )
    
    (var-set escrow-counter new-escrow-id)
    (ok new-escrow-id)
  )
)

;; Fund escrow account
(define-public (fund-escrow (escrow-id uint) (amount uint))
  (let
    (
      (escrow-data (unwrap! (map-get? escrow-accounts escrow-id) ERR_ESCROW_NOT_FOUND))
      (property-allocation (unwrap! (map-get? property-share-allocations (get property-id escrow-data)) ERR_PROPERTY_NOT_FOUND))
      (new-balance (+ (get current-balance escrow-data) amount))
    )
    (asserts! (get is-active escrow-data) ERR_INVALID_PARAMETERS)
    (asserts! (not (get is-released escrow-data)) ERR_ESCROW_ALREADY_RELEASED)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Update escrow balance
    (map-set escrow-accounts
      escrow-id
      (merge escrow-data { current-balance: new-balance })
    )
    
    ;; Update property maintenance fund
    (map-set property-share-allocations
      (get property-id escrow-data)
      (merge property-allocation
        { maintenance-fund-balance: (+ (get maintenance-fund-balance property-allocation) amount) }
      )
    )
    
    (ok new-balance)
  )
)

;; Release escrow funds (admin only)
(define-public (release-escrow (escrow-id uint) (recipient principal))
  (let
    (
      (escrow-data (unwrap! (map-get? escrow-accounts escrow-id) ERR_ESCROW_NOT_FOUND))
      (release-amount (get current-balance escrow-data))
    )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (get is-active escrow-data) ERR_INVALID_PARAMETERS)
    (asserts! (not (get is-released escrow-data)) ERR_ESCROW_ALREADY_RELEASED)
    (asserts! (> release-amount u0) ERR_INSUFFICIENT_ESCROW)
    
    ;; Mark escrow as released
    (map-set escrow-accounts
      escrow-id
      (merge escrow-data
        {
          is-released: true,
          released-to: (some recipient),
          released-at: (some stacks-block-height),
          is-active: false
        }
      )
    )
    
    (ok release-amount)
  )
)

;; Distribute dividends to token holders
(define-public (distribute-dividends
  (property-id uint)
  (total-amount uint)
)
  (let
    (
      (property-allocation (unwrap! (map-get? property-share-allocations property-id) ERR_PROPERTY_NOT_FOUND))
      (total-tokens (get total-tokens-issued property-allocation))
      (amount-per-token (/ total-amount total-tokens))
      (new-dividend-id (+ (var-get dividend-counter) u1))
    )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (> total-amount u0) ERR_INVALID_AMOUNT)
    (asserts! (> total-tokens u0) ERR_INVALID_PARAMETERS)
    
    ;; Create dividend distribution
    (map-set dividend-distributions
      new-dividend-id
      {
        property-id: property-id,
        total-amount: total-amount,
        amount-per-token: amount-per-token,
        distribution-date: stacks-block-height,
        snapshot-block: stacks-block-height,
        is-active: true,
        total-claimed: u0
      }
    )
    
    ;; Update property allocation
    (map-set property-share-allocations
      property-id
      (merge property-allocation
        { last-dividend-distribution: stacks-block-height }
      )
    )
    
    (var-set dividend-counter new-dividend-id)
    (ok new-dividend-id)
  )
)

;; Transfer COOP tokens between members
(define-public (transfer-tokens (amount uint) (recipient principal))
  (let
    (
      (sender-balance (default-to u0 (map-get? coop-balances tx-sender)))
      (recipient-balance (default-to u0 (map-get? coop-balances recipient)))
    )
    (asserts! (>= sender-balance amount) ERR_INSUFFICIENT_BALANCE)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Transfer tokens
    (map-set coop-balances tx-sender (- sender-balance amount))
    (map-set coop-balances recipient (+ recipient-balance amount))
    
    (ok true)
  )
)

;; ===== READ-ONLY FUNCTIONS =====

;; Get COOP token balance
(define-read-only (get-token-balance (account principal))
  (default-to u0 (map-get? coop-balances account))
)

;; Get property share allocation
(define-read-only (get-property-allocation (property-id uint))
  (map-get? property-share-allocations property-id)
)

;; Get member holdings
(define-read-only (get-member-holdings (member-principal principal) (property-id uint))
  (map-get? member-token-holdings { member-principal: member-principal, property-id: property-id })
)

;; Get payment record
(define-read-only (get-payment-record (payment-id uint))
  (map-get? payment-records payment-id)
)

;; Get escrow account
(define-read-only (get-escrow-account (escrow-id uint))
  (map-get? escrow-accounts escrow-id)
)

;; Get property escrows
(define-read-only (get-property-escrows (property-id uint))
  (default-to (list) (map-get? property-escrows property-id))
)

;; Get dividend distribution
(define-read-only (get-dividend-distribution (dividend-id uint))
  (map-get? dividend-distributions dividend-id)
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-coop-supply: (var-get total-coop-supply),
    total-payments: (var-get payment-counter),
    total-escrows: (var-get escrow-counter),
    total-dividends: (var-get dividend-counter)
  }
)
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

