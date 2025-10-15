;; title: housing-registry
;; version:
;; summary:
;; description:
;; CoHome Housing Registry Contract
;; Manages property registration, member allocation, governance, and maintenance proposals

;; ===== CONSTANTS =====
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_PROPERTY_NOT_FOUND (err u101))
(define-constant ERR_MEMBER_NOT_FOUND (err u102))
(define-constant ERR_INSUFFICIENT_SHARES (err u103))
(define-constant ERR_PROPERTY_ALREADY_EXISTS (err u104))
(define-constant ERR_MEMBER_ALREADY_EXISTS (err u105))
(define-constant ERR_PROPOSAL_NOT_FOUND (err u106))
(define-constant ERR_ALREADY_VOTED (err u107))
(define-constant ERR_INVALID_PARAMETERS (err u108))
(define-constant ERR_VOTING_CLOSED (err u109))
(define-constant ERR_INSUFFICIENT_APPROVAL (err u110))

;; Voting and governance constants
(define-constant VOTING_PERIOD_BLOCKS u1008) ;; ~7 days (144 blocks per day)
(define-constant MIN_APPROVAL_PERCENTAGE u51) ;; 51% approval required
(define-constant MAX_PROPERTIES u1000)
(define-constant MAX_MEMBERS_PER_PROPERTY u100)

;; ===== DATA VARIABLES =====
(define-data-var property-counter uint u0)
(define-data-var member-counter uint u0)
(define-data-var proposal-counter uint u0)
(define-data-var maintenance-request-counter uint u0)

;; ===== DATA MAPS =====

;; Property registry
(define-map properties
  uint ;; property-id
  {
    owner: principal,
    address: (string-ascii 200),
    total-shares: uint,
    allocated-shares: uint,
    monthly-payment-per-share: uint,
    minimum-shares-required: uint,
    created-at: uint,
    is-active: bool,
    property-type: (string-ascii 50), ;; "residential", "commercial", "mixed"
    description: (string-ascii 500)
  }
)

;; Member information
(define-map members
  uint ;; member-id
  {
    principal-address: principal,
    property-id: uint,
    shares-owned: uint,
    joined-at: uint,
    last-payment: uint,
    is-active: bool,
    member-info-hash: (string-ascii 64), ;; IPFS hash for additional info
    voting-power: uint
  }
)

;; Principal to member-id mapping
(define-map member-principals
  { principal-address: principal, property-id: uint }
  uint ;; member-id
)

;; Property members list
(define-map property-members
  uint ;; property-id
  (list 100 uint) ;; List of member-ids
)

;; Governance proposals
(define-map proposals
  uint ;; proposal-id
  {
    property-id: uint,
    proposer: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    proposal-type: (string-ascii 50), ;; "maintenance", "budget", "member", "rule-change"
    amount-requested: uint,
    created-at: uint,
    voting-ends-at: uint,
    yes-votes: uint,
    no-votes: uint,
    total-voting-power: uint,
    is-executed: bool,
    is-active: bool
  }
)

;; Individual votes on proposals
(define-map proposal-votes
  { proposal-id: uint, voter: principal }
  {
    vote: bool, ;; true for yes, false for no
    voting-power: uint,
    voted-at: uint
  }
)

;; Maintenance requests
(define-map maintenance-requests
  uint ;; request-id
  {
    property-id: uint,
    requester: principal,
    title: (string-ascii 100),
    description: (string-ascii 300),
    estimated-cost: uint,
    priority: (string-ascii 20), ;; "low", "medium", "high", "emergency"
    status: (string-ascii 20), ;; "pending", "approved", "in-progress", "completed", "rejected"
    created-at: uint,
    approved-at: (optional uint),
    completed-at: (optional uint),
    actual-cost: (optional uint)
  }
)

;; Property maintenance history
(define-map property-maintenance
  uint ;; property-id
  (list 50 uint) ;; List of maintenance request-ids
)

;; Share transfer approvals
(define-map share-transfer-approvals
  { from-member: uint, to-principal: principal, shares: uint }
  {
    approved-at: uint,
    expires-at: uint,
    is-used: bool
  }
)

;; ===== PUBLIC FUNCTIONS =====

;; Register a new cooperative property
(define-public (register-property
  (address (string-ascii 200))
  (total-shares uint)
  (monthly-payment-per-share uint)
  (minimum-shares-required uint)
  (property-type (string-ascii 50))
  (description (string-ascii 500))
)
  (let
    (
      (new-property-id (+ (var-get property-counter) u1))
    )
    (asserts! (> total-shares u0) ERR_INVALID_PARAMETERS)
    (asserts! (> monthly-payment-per-share u0) ERR_INVALID_PARAMETERS)
    (asserts! (> minimum-shares-required u0) ERR_INVALID_PARAMETERS)
    (asserts! (<= minimum-shares-required total-shares) ERR_INVALID_PARAMETERS)
    (asserts! (> (len address) u0) ERR_INVALID_PARAMETERS)
    
    ;; Create property record
    (map-set properties
      new-property-id
      {
        owner: tx-sender,
        address: address,
        total-shares: total-shares,
        allocated-shares: u0,
        monthly-payment-per-share: monthly-payment-per-share,
        minimum-shares-required: minimum-shares-required,
        created-at: stacks-block-height,
        is-active: true,
        property-type: property-type,
        description: description
      }
    )
    
    ;; Initialize empty members list
    (map-set property-members new-property-id (list))
    
    ;; Initialize empty maintenance list
    (map-set property-maintenance new-property-id (list))
    
    (var-set property-counter new-property-id)
    (ok new-property-id)
  )
)

;; Join a cooperative as a member
(define-public (join-cooperative
  (property-id uint)
  (shares-to-purchase uint)
  (member-info-hash (string-ascii 64))
)
  (let
    (
      (property-data (unwrap! (map-get? properties property-id) ERR_PROPERTY_NOT_FOUND))
      (existing-member (map-get? member-principals { principal-address: tx-sender, property-id: property-id }))
      (new-member-id (+ (var-get member-counter) u1))
      (new-allocated-shares (+ (get allocated-shares property-data) shares-to-purchase))
      (current-members (default-to (list) (map-get? property-members property-id)))
    )
    (asserts! (is-none existing-member) ERR_MEMBER_ALREADY_EXISTS)
    (asserts! (get is-active property-data) ERR_INVALID_PARAMETERS)
    (asserts! (>= shares-to-purchase (get minimum-shares-required property-data)) ERR_INSUFFICIENT_SHARES)
    (asserts! (<= new-allocated-shares (get total-shares property-data)) ERR_INSUFFICIENT_SHARES)
    
    ;; Create member record
    (map-set members
      new-member-id
      {
        principal-address: tx-sender,
        property-id: property-id,
        shares-owned: shares-to-purchase,
        joined-at: stacks-block-height,
        last-payment: stacks-block-height,
        is-active: true,
        member-info-hash: member-info-hash,
        voting-power: shares-to-purchase
      }
    )
    
    ;; Map principal to member-id
    (map-set member-principals
      { principal-address: tx-sender, property-id: property-id }
      new-member-id
    )
    
    ;; Add to property members list
    (map-set property-members
      property-id
      (unwrap-panic (as-max-len? (append current-members new-member-id) u100))
    )
    
    ;; Update property allocated shares
    (map-set properties
      property-id
      (merge property-data { allocated-shares: new-allocated-shares })
    )
    
    (var-set member-counter new-member-id)
    (ok new-member-id)
  )
)

;; Submit a governance proposal
(define-public (submit-proposal
  (property-id uint)
  (title (string-ascii 100))
  (description (string-ascii 500))
  (proposal-type (string-ascii 50))
  (amount-requested uint)
)
  (let
    (
      (property-data (unwrap! (map-get? properties property-id) ERR_PROPERTY_NOT_FOUND))
      (member-lookup (map-get? member-principals { principal-address: tx-sender, property-id: property-id }))
      (member-id (unwrap! member-lookup ERR_MEMBER_NOT_FOUND))
      (member-data (unwrap! (map-get? members member-id) ERR_MEMBER_NOT_FOUND))
      (new-proposal-id (+ (var-get proposal-counter) u1))
      (voting-ends-at (+ stacks-block-height VOTING_PERIOD_BLOCKS))
      (total-voting-power (get allocated-shares property-data))
    )
    (asserts! (get is-active member-data) ERR_UNAUTHORIZED)
    (asserts! (> (len title) u0) ERR_INVALID_PARAMETERS)
    
    ;; Create proposal
    (map-set proposals
      new-proposal-id
      {
        property-id: property-id,
        proposer: tx-sender,
        title: title,
        description: description,
        proposal-type: proposal-type,
        amount-requested: amount-requested,
        created-at: stacks-block-height,
        voting-ends-at: voting-ends-at,
        yes-votes: u0,
        no-votes: u0,
        total-voting-power: total-voting-power,
        is-executed: false,
        is-active: true
      }
    )
    
    (var-set proposal-counter new-proposal-id)
    (ok new-proposal-id)
  )
)

;; Vote on a governance proposal
(define-public (vote-proposal (proposal-id uint) (vote bool))
  (let
    (
      (proposal-data (unwrap! (map-get? proposals proposal-id) ERR_PROPOSAL_NOT_FOUND))
      (property-id (get property-id proposal-data))
      (member-lookup (map-get? member-principals { principal-address: tx-sender, property-id: property-id }))
      (member-id (unwrap! member-lookup ERR_MEMBER_NOT_FOUND))
      (member-data (unwrap! (map-get? members member-id) ERR_MEMBER_NOT_FOUND))
      (existing-vote (map-get? proposal-votes { proposal-id: proposal-id, voter: tx-sender }))
      (voting-power (get voting-power member-data))
      (current-yes-votes (get yes-votes proposal-data))
      (current-no-votes (get no-votes proposal-data))
    )
    (asserts! (is-none existing-vote) ERR_ALREADY_VOTED)
    (asserts! (get is-active member-data) ERR_UNAUTHORIZED)
    (asserts! (get is-active proposal-data) ERR_VOTING_CLOSED)
    (asserts! (<= stacks-block-height (get voting-ends-at proposal-data)) ERR_VOTING_CLOSED)
    
    ;; Record the vote
    (map-set proposal-votes
      { proposal-id: proposal-id, voter: tx-sender }
      {
        vote: vote,
        voting-power: voting-power,
        voted-at: stacks-block-height
      }
    )
    
    ;; Update proposal vote counts
    (map-set proposals
      proposal-id
      (merge proposal-data
        {
          yes-votes: (if vote (+ current-yes-votes voting-power) current-yes-votes),
          no-votes: (if vote current-no-votes (+ current-no-votes voting-power))
        }
      )
    )
    
    (ok true)
  )
)

;; Submit a maintenance request
(define-public (submit-maintenance-request
  (property-id uint)
  (title (string-ascii 100))
  (description (string-ascii 300))
  (estimated-cost uint)
  (priority (string-ascii 20))
)
  (let
    (
      (property-data (unwrap! (map-get? properties property-id) ERR_PROPERTY_NOT_FOUND))
      (member-lookup (map-get? member-principals { principal-address: tx-sender, property-id: property-id }))
      (member-id (unwrap! member-lookup ERR_MEMBER_NOT_FOUND))
      (member-data (unwrap! (map-get? members member-id) ERR_MEMBER_NOT_FOUND))
      (new-request-id (+ (var-get maintenance-request-counter) u1))
      (current-maintenance (default-to (list) (map-get? property-maintenance property-id)))
    )
    (asserts! (get is-active member-data) ERR_UNAUTHORIZED)
    (asserts! (> (len title) u0) ERR_INVALID_PARAMETERS)
    
    ;; Create maintenance request
    (map-set maintenance-requests
      new-request-id
      {
        property-id: property-id,
        requester: tx-sender,
        title: title,
        description: description,
        estimated-cost: estimated-cost,
        priority: priority,
        status: "pending",
        created-at: stacks-block-height,
        approved-at: none,
        completed-at: none,
        actual-cost: none
      }
    )
    
    ;; Add to property maintenance list
    (map-set property-maintenance
      property-id
      (unwrap-panic (as-max-len? (append current-maintenance new-request-id) u50))
    )
    
    (var-set maintenance-request-counter new-request-id)
    (ok new-request-id)
  )
)

;; Execute an approved proposal (admin or property owner)
(define-public (execute-proposal (proposal-id uint))
  (let
    (
      (proposal-data (unwrap! (map-get? proposals proposal-id) ERR_PROPOSAL_NOT_FOUND))
      (property-data (unwrap! (map-get? properties (get property-id proposal-data)) ERR_PROPERTY_NOT_FOUND))
      (yes-votes (get yes-votes proposal-data))
      (total-voting-power (get total-voting-power proposal-data))
      (approval-percentage (/ (* yes-votes u100) total-voting-power))
    )
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER) (is-eq tx-sender (get owner property-data))) ERR_UNAUTHORIZED)
    (asserts! (not (get is-executed proposal-data)) ERR_INVALID_PARAMETERS)
    (asserts! (> stacks-block-height (get voting-ends-at proposal-data)) ERR_VOTING_CLOSED)
    (asserts! (>= approval-percentage MIN_APPROVAL_PERCENTAGE) ERR_INSUFFICIENT_APPROVAL)
    
    ;; Mark proposal as executed
    (map-set proposals
      proposal-id
      (merge proposal-data { is-executed: true, is-active: false })
    )
    
    (ok true)
  )
)

;; ===== READ-ONLY FUNCTIONS =====

;; Get property information
(define-read-only (get-property (property-id uint))
  (map-get? properties property-id)
)

;; Get member information
(define-read-only (get-member (member-id uint))
  (map-get? members member-id)
)

;; Get member by principal and property
(define-read-only (get-member-by-principal (principal-address principal) (property-id uint))
  (match (map-get? member-principals { principal-address: principal-address, property-id: property-id })
    member-id (map-get? members member-id)
    none
  )
)

;; Get property members list
(define-read-only (get-property-members (property-id uint))
  (default-to (list) (map-get? property-members property-id))
)

;; Get proposal information
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals proposal-id)
)

;; Get vote information
(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? proposal-votes { proposal-id: proposal-id, voter: voter })
)

;; Get maintenance request
(define-read-only (get-maintenance-request (request-id uint))
  (map-get? maintenance-requests request-id)
)

;; Get property maintenance history
(define-read-only (get-property-maintenance (property-id uint))
  (default-to (list) (map-get? property-maintenance property-id))
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-properties: (var-get property-counter),
    total-members: (var-get member-counter),
    total-proposals: (var-get proposal-counter),
    total-maintenance-requests: (var-get maintenance-request-counter)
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

