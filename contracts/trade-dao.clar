;; TradeDAO - Blockchain Import-Export DAO Smart Contract
;; A decentralized system for managing customs and international trade transparently

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u1001))
(define-constant ERR_NOT_FOUND (err u1002))
(define-constant ERR_INVALID_STATUS (err u1003))
(define-constant ERR_INSUFFICIENT_FUNDS (err u1004))
(define-constant ERR_ALREADY_EXISTS (err u1005))
(define-constant ERR_INVALID_AMOUNT (err u1006))
(define-constant ERR_VOTING_CLOSED (err u1007))

;; Data Variables
(define-data-var permit-counter uint u0)
(define-data-var declaration-counter uint u0)
(define-data-var proposal-counter uint u0)
(define-data-var dao-fee-rate uint u5) ;; 5% default fee rate
(define-data-var min-deposit uint u1000) ;; Minimum deposit for permits

;; Data Maps
;; Trade Permits Storage
(define-map trade-permits uint {
  permit-id: uint,
  importer: principal,
  exporter: principal,
  goods-description: (string-ascii 256),
  goods-value: uint,
  origin-country: (string-ascii 64),
  destination-country: (string-ascii 64),
  status: (string-ascii 32),
  created-at: uint,
  approved-at: (optional uint),
  customs-fee: uint,
  processing-fee: uint
})

;; Customs Declarations Storage
(define-map customs-declarations uint {
  declaration-id: uint,
  permit-id: uint,
  declarant: principal,
  declared-value: uint,
  customs-duty: uint,
  inspection-required: bool,
  status: (string-ascii 32),
  submitted-at: uint,
  processed-at: (optional uint)
})

;; DAO Members Storage
(define-map dao-members principal {
  member-address: principal,
  role: (string-ascii 32),
  joined-at: uint,
  voting-power: uint,
  reputation-score: uint,
  active: bool
})

;; DAO Proposals Storage
(define-map dao-proposals uint {
  proposal-id: uint,
  proposer: principal,
  title: (string-ascii 128),
  description: (string-ascii 512),
  proposal-type: (string-ascii 32),
  votes-for: uint,
  votes-against: uint,
  created-at: uint,
  voting-deadline: uint,
  executed: bool,
  status: (string-ascii 32)
})

;; Vote Records
(define-map member-votes {member: principal, proposal-id: uint} {
  vote: bool,
  voting-power-used: uint,
  voted-at: uint
})

;; Fee Collections
(define-map fee-collections principal uint)

;; Member Management Functions

;; Register as DAO member
(define-public (register-member (role (string-ascii 32)))
  (let ((member-exists (map-get? dao-members tx-sender)))
    (if (is-none member-exists)
      (begin
        (map-set dao-members tx-sender {
          member-address: tx-sender,
          role: role,
          joined-at: stacks-block-height,
          voting-power: u1,
          reputation-score: u100,
          active: true
        })
        (ok true)
      )
      (err ERR_ALREADY_EXISTS)
    )
  )
)

;; Update member role (admin only)
(define-public (update-member-role (member principal) (new-role (string-ascii 32)))
  (let ((admin-check (unwrap! (get-member-role tx-sender) ERR_UNAUTHORIZED))
        (member-data (unwrap! (map-get? dao-members member) ERR_NOT_FOUND)))
    (if (is-eq admin-check "admin")
      (begin
        (map-set dao-members member 
          (merge member-data { role: new-role }))
        (ok true)
      )
      ERR_UNAUTHORIZED
    )
  )
)

;; Trade Permit Functions

;; Create new trade permit
(define-public (create-permit 
  (exporter principal)
  (goods-description (string-ascii 256))
  (goods-value uint)
  (origin-country (string-ascii 64))
  (destination-country (string-ascii 64)))
  (let ((permit-id (+ (var-get permit-counter) u1))
        (customs-fee (calculate-customs-fee goods-value))
        (processing-fee (var-get min-deposit)))
    (if (>= goods-value processing-fee)
      (begin
        ;; Transfer processing fee to contract
        (try! (stx-transfer? processing-fee tx-sender (as-contract tx-sender)))
        
        ;; Create permit record
        (map-set trade-permits permit-id {
          permit-id: permit-id,
          importer: tx-sender,
          exporter: exporter,
          goods-description: goods-description,
          goods-value: goods-value,
          origin-country: origin-country,
          destination-country: destination-country,
          status: "pending",
          created-at: stacks-block-height,
          approved-at: none,
          customs-fee: customs-fee,
          processing-fee: processing-fee
        })
        
        ;; Increment counter
        (var-set permit-counter permit-id)
        (ok permit-id)
      )
      ERR_INSUFFICIENT_FUNDS
    )
  )
)

;; Approve trade permit (admin/inspector only)
(define-public (approve-permit (permit-id uint))
  (let ((user-role (unwrap! (get-member-role tx-sender) ERR_UNAUTHORIZED))
        (permit-data (unwrap! (map-get? trade-permits permit-id) ERR_NOT_FOUND)))
    (if (or (is-eq user-role "admin") (is-eq user-role "inspector"))
      (if (is-eq (get status permit-data) "pending")
        (begin
          (map-set trade-permits permit-id
            (merge permit-data {
              status: "approved",
              approved-at: (some stacks-block-height)
            }))
          (ok true)
        )
        ERR_INVALID_STATUS
      )
      ERR_UNAUTHORIZED
    )
  )
)

;; Complete trade permit
(define-public (complete-permit (permit-id uint))
  (let ((permit-data (unwrap! (map-get? trade-permits permit-id) ERR_NOT_FOUND)))
    (if (is-eq (get importer permit-data) tx-sender)
      (if (is-eq (get status permit-data) "approved")
        (begin
          (map-set trade-permits permit-id
            (merge permit-data { status: "completed" }))
          (ok true)
        )
        ERR_INVALID_STATUS
      )
      ERR_UNAUTHORIZED
    )
  )
)

;; Customs Declaration Functions

;; Submit customs declaration
(define-public (submit-customs-declaration 
  (permit-id uint)
  (declared-value uint)
  (inspection-required bool))
  (let ((declaration-id (+ (var-get declaration-counter) u1))
        (permit-data (unwrap! (map-get? trade-permits permit-id) ERR_NOT_FOUND))
        (customs-duty (calculate-customs-fee declared-value)))
    (if (is-eq (get importer permit-data) tx-sender)
      (if (is-eq (get status permit-data) "approved")
        (begin
          ;; Transfer customs duty
          (try! (stx-transfer? customs-duty tx-sender (as-contract tx-sender)))
          
          ;; Create declaration record
          (map-set customs-declarations declaration-id {
            declaration-id: declaration-id,
            permit-id: permit-id,
            declarant: tx-sender,
            declared-value: declared-value,
            customs-duty: customs-duty,
            inspection-required: inspection-required,
            status: "submitted",
            submitted-at: stacks-block-height,
            processed-at: none
          })
          
          ;; Increment counter
          (var-set declaration-counter declaration-id)
          (ok declaration-id)
        )
        ERR_INVALID_STATUS
      )
      ERR_UNAUTHORIZED
    )
  )
)

;; Process customs declaration (inspector only)
(define-public (process-customs-declaration (declaration-id uint) (approved bool))
  (let ((user-role (unwrap! (get-member-role tx-sender) ERR_UNAUTHORIZED))
        (declaration-data (unwrap! (map-get? customs-declarations declaration-id) ERR_NOT_FOUND)))
    (if (or (is-eq user-role "admin") (is-eq user-role "inspector"))
      (if (is-eq (get status declaration-data) "submitted")
        (begin
          (map-set customs-declarations declaration-id
            (merge declaration-data {
              status: (if approved "approved" "rejected"),
              processed-at: (some stacks-block-height)
            }))
          (ok true)
        )
        ERR_INVALID_STATUS
      )
      ERR_UNAUTHORIZED
    )
  )
)

;; DAO Governance Functions

;; Create governance proposal
(define-public (create-proposal 
  (title (string-ascii 128))
  (description (string-ascii 512))
  (proposal-type (string-ascii 32)))
  (let ((proposal-id (+ (var-get proposal-counter) u1))
        (member-data (unwrap! (map-get? dao-members tx-sender) ERR_UNAUTHORIZED)))
    (if (get active member-data)
      (begin
        (map-set dao-proposals proposal-id {
          proposal-id: proposal-id,
          proposer: tx-sender,
          title: title,
          description: description,
          proposal-type: proposal-type,
          votes-for: u0,
          votes-against: u0,
          created-at: stacks-block-height,
          voting-deadline: (+ stacks-block-height u1440), ;; 1440 blocks (~10 days)
          executed: false,
          status: "active"
        })
        (var-set proposal-counter proposal-id)
        (ok proposal-id)
      )
      ERR_UNAUTHORIZED
    )
  )
)

;; Vote on proposal
(define-public (vote-on-proposal (proposal-id uint) (vote bool))
  (let ((proposal-data (unwrap! (map-get? dao-proposals proposal-id) ERR_NOT_FOUND))
        (member-data (unwrap! (map-get? dao-members tx-sender) ERR_UNAUTHORIZED))
        (existing-vote (map-get? member-votes {member: tx-sender, proposal-id: proposal-id})))
    (if (< stacks-block-height (get voting-deadline proposal-data))
      (if (is-none existing-vote)
        (if (get active member-data)
          (let ((voting-power (get voting-power member-data)))
            ;; Record vote
            (map-set member-votes {member: tx-sender, proposal-id: proposal-id} {
              vote: vote,
              voting-power-used: voting-power,
              voted-at: stacks-block-height
            })
            ;; Update proposal vote counts
            (map-set dao-proposals proposal-id
              (merge proposal-data {
                votes-for: (if vote (+ (get votes-for proposal-data) voting-power) (get votes-for proposal-data)),
                votes-against: (if vote (get votes-against proposal-data) (+ (get votes-against proposal-data) voting-power))
              }))
            (ok true)
          )
          ERR_UNAUTHORIZED
        )
        ERR_ALREADY_EXISTS
      )
      ERR_VOTING_CLOSED
    )
  )
)

;; Helper Functions

;; Calculate customs fee based on goods value
(define-private (calculate-customs-fee (goods-value uint))
  (/ (* goods-value (var-get dao-fee-rate)) u100)
)

;; Get member role
(define-private (get-member-role (member principal))
  (match (map-get? dao-members member)
    member-data (some (get role member-data))
    none
  )
)

;; Read-only Functions

;; Get trade permit details
(define-read-only (get-permit (permit-id uint))
  (map-get? trade-permits permit-id)
)

;; Get customs declaration details
(define-read-only (get-declaration (declaration-id uint))
  (map-get? customs-declarations declaration-id)
)

;; Get DAO member details
(define-read-only (get-member (member principal))
  (map-get? dao-members member)
)

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
  (map-get? dao-proposals proposal-id)
)

;; Get current permit counter
(define-read-only (get-permit-counter)
  (var-get permit-counter)
)

;; Get current declaration counter
(define-read-only (get-declaration-counter)
  (var-get declaration-counter)
)

;; Get current proposal counter
(define-read-only (get-proposal-counter)
  (var-get proposal-counter)
)

;; Get contract balance
(define-read-only (get-contract-balance)
  (stx-get-balance (as-contract tx-sender))
)

;; Initialize contract (set initial admin)
(define-public (initialize)
  (begin
    (map-set dao-members CONTRACT_OWNER {
      member-address: CONTRACT_OWNER,
      role: "admin",
      joined-at: stacks-block-height,
      voting-power: u10,
      reputation-score: u1000,
      active: true
    })
    (ok true)
  )
)

;; title: trade-dao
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

