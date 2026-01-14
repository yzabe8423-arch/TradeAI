;; TradeAI - AI Trading Co-op DAO Smart Contract
;; A decentralized autonomous organization for managing algorithmic trading bots

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u1001))
(define-constant ERR-ALREADY-MEMBER (err u1002))
(define-constant ERR-NOT-MEMBER (err u1003))
(define-constant ERR-INSUFFICIENT-STAKE (err u1004))
(define-constant ERR-BOT-NOT-FOUND (err u1005))
(define-constant ERR-BOT-ALREADY-EXISTS (err u1006))
(define-constant ERR-PROPOSAL-NOT-FOUND (err u1007))
(define-constant ERR-ALREADY-VOTED (err u1008))
(define-constant ERR-VOTING-ENDED (err u1009))
(define-constant ERR-INSUFFICIENT-QUORUM (err u1010))
(define-constant ERR-BOT-INACTIVE (err u1011))
(define-constant ERR-INVALID-AMOUNT (err u1012))
(define-constant ERR-CONTRACT-PAUSED (err u1013))
(define-constant ERR-INSUFFICIENT-FUNDS (err u1014))
(define-constant ERR-POSITION-LIMIT-EXCEEDED (err u1015))

;; Contract constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MINIMUM-STAKE u1000000000) ;; 1000 STX
(define-constant VOTING-PERIOD u1008) ;; ~7 days in blocks
(define-constant QUORUM-THRESHOLD u10) ;; 10% of total stakes
(define-constant MAX-POSITION-RATIO u20) ;; 20% max position per bot
(define-constant PLATFORM-FEE u300) ;; 3% fee (in basis points)

;; Contract state variables
(define-data-var contract-paused bool false)
(define-data-var total-staked uint u0)
(define-data-var total-members uint u0)
(define-data-var treasury-balance uint u0)
(define-data-var next-proposal-id uint u1)
(define-data-var next-bot-id uint u1)

;; Member data structure
(define-map members principal {
    stake: uint,
    reputation: uint,
    join-block: uint,
    total-earned: uint,
    votes-cast: uint
})

;; Trading bot data structure
(define-map trading-bots uint {
    operator: principal,
    name: (string-ascii 64),
    description: (string-ascii 256),
    stake-required: uint,
    max-position: uint,
    performance-score: uint,
    total-trades: uint,
    successful-trades: uint,
    total-profit: uint,
    is-active: bool,
    created-block: uint
})

;; Bot positions tracking
(define-map bot-positions uint uint)

;; Proposal data structure
(define-map proposals uint {
    proposer: principal,
    title: (string-ascii 128),
    description: (string-ascii 512),
    proposal-type: (string-ascii 32),
    target-bot-id: (optional uint),
    amount: uint,
    votes-for: uint,
    votes-against: uint,
    start-block: uint,
    end-block: uint,
    executed: bool,
    passed: bool
})

;; Voting records
(define-map votes {proposal-id: uint, voter: principal} {
    vote: bool,
    stake-weight: uint
})

;; Member rewards tracking
(define-map member-rewards principal uint)

;; Bot operator performance bonuses
(define-map operator-bonuses principal uint)

;; Events for external monitoring
(define-data-var last-event-id uint u0)
(define-map events uint {
    event-type: (string-ascii 32),
    principal: (optional principal),
    amount: (optional uint),
    bot-id: (optional uint),
    block-height: uint
})

;; Helper function to emit events
(define-private (emit-event (event-type (string-ascii 32)) 
                          (principal-opt (optional principal))
                          (amount-opt (optional uint))
                          (bot-id-opt (optional uint)))
    (let ((event-id (+ (var-get last-event-id) u1)))
        (var-set last-event-id event-id)
        (map-set events event-id {
            event-type: event-type,
            principal: principal-opt,
            amount: amount-opt,
            bot-id: bot-id-opt,
            block-height: stacks-block-height
        })
        event-id))

;; Check if contract is paused
(define-private (check-not-paused)
    (if (var-get contract-paused)
        (err ERR-CONTRACT-PAUSED)
        (ok true)))

;; Join DAO as a member
(define-public (join-dao (stake-amount uint))
    (let ((caller tx-sender))
        (asserts! (is-none (map-get? members caller)) ERR-ALREADY-MEMBER)
        (asserts! (>= stake-amount MINIMUM-STAKE) ERR-INSUFFICIENT-STAKE)
        (unwrap! (check-not-paused) ERR-CONTRACT-PAUSED)
        
        ;; Transfer stake to contract
        (try! (stx-transfer? stake-amount caller (as-contract tx-sender)))
        
        ;; Add member
        (map-set members caller {
            stake: stake-amount,
            reputation: u100, ;; Starting reputation
            join-block: stacks-block-height,
            total-earned: u0,
            votes-cast: u0
        })
        
        ;; Update totals
        (var-set total-staked (+ (var-get total-staked) stake-amount))
        (var-set total-members (+ (var-get total-members) u1))
        
        ;; Emit event
        (emit-event "member-joined" (some caller) (some stake-amount) none)
        (ok true)))

;; Increase stake
(define-public (increase-stake (additional-amount uint))
    (let ((caller tx-sender)
          (member-data (unwrap! (map-get? members caller) ERR-NOT-MEMBER)))
        (unwrap! (check-not-paused) ERR-CONTRACT-PAUSED)
        (asserts! (> additional-amount u0) ERR-INVALID-AMOUNT)
        
        ;; Transfer additional stake
        (try! (stx-transfer? additional-amount caller (as-contract tx-sender)))
        
        ;; Update member stake
        (map-set members caller (merge member-data {
            stake: (+ (get stake member-data) additional-amount)
        }))
        
        ;; Update total
        (var-set total-staked (+ (var-get total-staked) additional-amount))
        
        (emit-event "stake-increased" (some caller) (some additional-amount) none)
        (ok true)))

;; Register a new trading bot
(define-public (register-bot (name (string-ascii 64))
                           (description (string-ascii 256))
                           (stake-required uint)
                           (max-position uint))
    (let ((caller tx-sender)
          (bot-id (var-get next-bot-id))
          (member-data (unwrap! (map-get? members caller) ERR-NOT-MEMBER)))
        (unwrap! (check-not-paused) ERR-CONTRACT-PAUSED)
        (asserts! (>= (get stake member-data) stake-required) ERR-INSUFFICIENT-STAKE)
        (asserts! (is-none (map-get? trading-bots bot-id)) ERR-BOT-ALREADY-EXISTS)
        
        ;; Create bot entry
        (map-set trading-bots bot-id {
            operator: caller,
            name: name,
            description: description,
            stake-required: stake-required,
            max-position: max-position,
            performance-score: u500, ;; Starting score (50%)
            total-trades: u0,
            successful-trades: u0,
            total-profit: u0,
            is-active: false, ;; Needs DAO approval
            created-block: stacks-block-height
        })
        
        ;; Update next bot ID
        (var-set next-bot-id (+ bot-id u1))
        
        (emit-event "bot-registered" (some caller) none (some bot-id))
        (ok bot-id)))

;; Create a proposal
(define-public (create-proposal (title (string-ascii 128))
                              (description (string-ascii 512))
                              (proposal-type (string-ascii 32))
                              (target-bot-id (optional uint))
                              (amount uint))
    (let ((caller tx-sender)
          (proposal-id (var-get next-proposal-id))
          (member-data (unwrap! (map-get? members caller) ERR-NOT-MEMBER)))
        (unwrap! (check-not-paused) ERR-CONTRACT-PAUSED)
        
        ;; Create proposal
        (map-set proposals proposal-id {
            proposer: caller,
            title: title,
            description: description,
            proposal-type: proposal-type,
            target-bot-id: target-bot-id,
            amount: amount,
            votes-for: u0,
            votes-against: u0,
            start-block: stacks-block-height,
            end-block: (+ stacks-block-height VOTING-PERIOD),
            executed: false,
            passed: false
        })
        
        ;; Update next proposal ID
        (var-set next-proposal-id (+ proposal-id u1))
        
        (emit-event "proposal-created" (some caller) none none)
        (ok proposal-id)))

;; Vote on a proposal
(define-public (vote (proposal-id uint) (vote-for bool))
    (let ((caller tx-sender)
          (member-data (unwrap! (map-get? members caller) ERR-NOT-MEMBER))
          (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
          (vote-key {proposal-id: proposal-id, voter: caller})
          (stake-weight (get stake member-data)))
        (unwrap! (check-not-paused) ERR-CONTRACT-PAUSED)
        (asserts! (is-none (map-get? votes vote-key)) ERR-ALREADY-VOTED)
        (asserts! (<= stacks-block-height (get end-block proposal)) ERR-VOTING-ENDED)
        
        ;; Record vote
        (map-set votes vote-key {
            vote: vote-for,
            stake-weight: stake-weight
        })
        
        ;; Update proposal vote counts
        (map-set proposals proposal-id (merge proposal {
            votes-for: (if vote-for 
                          (+ (get votes-for proposal) stake-weight)
                          (get votes-for proposal)),
            votes-against: (if vote-for 
                             (get votes-against proposal)
                             (+ (get votes-against proposal) stake-weight))
        }))
        
        ;; Update member votes cast
        (map-set members caller (merge member-data {
            votes-cast: (+ (get votes-cast member-data) u1)
        }))
        
        (emit-event "vote-cast" (some caller) none none)
        (ok true)))

;; Execute a proposal after voting period
(define-public (execute-proposal (proposal-id uint))
    (let ((proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
          (total-votes (+ (get votes-for proposal) (get votes-against proposal)))
          (required-quorum (/ (* (var-get total-staked) QUORUM-THRESHOLD) u100))
          (passed (> (get votes-for proposal) (get votes-against proposal))))
        (unwrap! (check-not-paused) ERR-CONTRACT-PAUSED)
        (asserts! (> stacks-block-height (get end-block proposal)) ERR-VOTING-ENDED)
        (asserts! (not (get executed proposal)) ERR-NOT-AUTHORIZED)
        (asserts! (>= total-votes required-quorum) ERR-INSUFFICIENT-QUORUM)
        
        ;; Mark as executed
        (map-set proposals proposal-id (merge proposal {
            executed: true,
            passed: passed
        }))
        
        ;; Execute if passed
        (if passed
            (begin 
                (try! (execute-proposal-action proposal-id (get proposal-type proposal) 
                                             (get target-bot-id proposal) (get amount proposal)))
                true)
            true)
        
        (emit-event "proposal-executed" none none none)
        (ok passed)))

;; Execute proposal action based on type
(define-private (execute-proposal-action (proposal-id uint) 
                                       (proposal-type (string-ascii 32))
                                       (target-bot-id (optional uint))
                                       (amount uint))
    (if (is-eq proposal-type "activate-bot")
        (activate-bot-internal (unwrap! target-bot-id ERR-BOT-NOT-FOUND))
        (if (is-eq proposal-type "deactivate-bot")
            (deactivate-bot-internal (unwrap! target-bot-id ERR-BOT-NOT-FOUND))
            (if (is-eq proposal-type "treasury-withdrawal")
                (treasury-withdrawal-internal amount)
                (ok true)))))

;; Internal function to activate bot
(define-private (activate-bot-internal (bot-id uint))
    (let ((bot (unwrap! (map-get? trading-bots bot-id) ERR-BOT-NOT-FOUND)))
        (map-set trading-bots bot-id (merge bot {is-active: true}))
        (ok true)))

;; Internal function to deactivate bot
(define-private (deactivate-bot-internal (bot-id uint))
    (let ((bot (unwrap! (map-get? trading-bots bot-id) ERR-BOT-NOT-FOUND)))
        (map-set trading-bots bot-id (merge bot {is-active: false}))
        (ok true)))

;; Internal treasury withdrawal
(define-private (treasury-withdrawal-internal (amount uint))
    (let ((current-balance (var-get treasury-balance)))
        (asserts! (>= current-balance amount) ERR-INSUFFICIENT-FUNDS)
        (var-set treasury-balance (- current-balance amount))
        (ok true)))

;; Record trading activity (called by authorized bots)
(define-public (record-trade (bot-id uint) (profit int) (position-size uint))
    (let ((bot (unwrap! (map-get? trading-bots bot-id) ERR-BOT-NOT-FOUND))
          (caller tx-sender)
          (current-position (default-to u0 (map-get? bot-positions bot-id)))
          (max-allowed-position (/ (* (var-get treasury-balance) MAX-POSITION-RATIO) u100)))
        (unwrap! (check-not-paused) ERR-CONTRACT-PAUSED)
        (asserts! (is-eq caller (get operator bot)) ERR-NOT-AUTHORIZED)
        (asserts! (get is-active bot) ERR-BOT-INACTIVE)
        (asserts! (<= (+ current-position position-size) max-allowed-position) ERR-POSITION-LIMIT-EXCEEDED)
        
        ;; Update bot statistics
        (let ((is-profitable (> profit 0))
              (new-total-trades (+ (get total-trades bot) u1))
              (new-successful-trades (if is-profitable 
                                       (+ (get successful-trades bot) u1)
                                       (get successful-trades bot)))
              (new-total-profit (if is-profitable 
                                  (+ (get total-profit bot) (to-uint profit))
                                  (get total-profit bot)))
              (new-performance-score (calculate-performance-score new-successful-trades new-total-trades)))
            
            (map-set trading-bots bot-id (merge bot {
                total-trades: new-total-trades,
                successful-trades: new-successful-trades,
                total-profit: new-total-profit,
                performance-score: new-performance-score
            }))
            
            ;; Update position
            (map-set bot-positions bot-id (+ current-position position-size))
            
            ;; If profitable, distribute rewards
            (if is-profitable
                (begin
                    (try! (distribute-profit (to-uint profit) bot-id))
                    true)
                true)
            
            (emit-event "trade-recorded" (some caller) (some position-size) (some bot-id))
            (ok true))))

;; Calculate performance score (0-1000, representing 0-100%)
(define-private (calculate-performance-score (successful uint) (total uint))
    (if (is-eq total u0)
        u500 ;; 50% default
        (/ (* successful u1000) total)))

;; Distribute profit among members and operator
(define-private (distribute-profit (profit-amount uint) (bot-id uint))
    (let ((bot (unwrap! (map-get? trading-bots bot-id) ERR-BOT-NOT-FOUND))
          (operator (get operator bot))
          (platform-fee-amount (/ (* profit-amount PLATFORM-FEE) u10000))
          (operator-bonus (/ (* profit-amount u1000) u10000)) ;; 10% to operator
          (member-share (- profit-amount platform-fee-amount operator-bonus)))
        
        ;; Add to treasury
        (var-set treasury-balance (+ (var-get treasury-balance) platform-fee-amount))
        
        ;; Add operator bonus
        (map-set operator-bonuses operator 
                (+ (default-to u0 (map-get? operator-bonuses operator)) operator-bonus))
        
        ;; Distribute among members based on stake proportion
        ;; This would normally iterate through all members, simplified here
        (ok true)))

;; Claim rewards for members
(define-public (claim-rewards)
    (let ((caller tx-sender)
          (reward-amount (default-to u0 (map-get? member-rewards caller))))
        (unwrap! (check-not-paused) ERR-CONTRACT-PAUSED)
        (asserts! (> reward-amount u0) ERR-INVALID-AMOUNT)
        
        ;; Reset rewards
        (map-delete member-rewards caller)
        
        ;; Transfer rewards
        (try! (as-contract (stx-transfer? reward-amount tx-sender caller)))
        
        (emit-event "rewards-claimed" (some caller) (some reward-amount) none)
        (ok reward-amount)))

;; Emergency pause function (owner only)
(define-public (pause-contract)
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (var-set contract-paused true)
        (emit-event "contract-paused" none none none)
        (ok true)))

;; Unpause contract (owner only)
(define-public (unpause-contract)
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (var-set contract-paused false)
        (emit-event "contract-unpaused" none none none)
        (ok true)))

;; Read-only functions for getting data

;; Get member information
(define-read-only (get-member-info (member principal))
    (map-get? members member))

;; Get bot information
(define-read-only (get-bot-info (bot-id uint))
    (map-get? trading-bots bot-id))

;; Get proposal information
(define-read-only (get-proposal-info (proposal-id uint))
    (map-get? proposals proposal-id))

;; Get contract stats
(define-read-only (get-contract-stats)
    {
        total-staked: (var-get total-staked),
        total-members: (var-get total-members),
        treasury-balance: (var-get treasury-balance),
        next-proposal-id: (var-get next-proposal-id),
        next-bot-id: (var-get next-bot-id),
        is-paused: (var-get contract-paused)
    })

;; Get member rewards
(define-read-only (get-member-rewards (member principal))
    (default-to u0 (map-get? member-rewards member)))

;; Get operator bonuses
(define-read-only (get-operator-bonuses (operator principal))
    (default-to u0 (map-get? operator-bonuses operator)))

;; Check if user has voted on proposal
(define-read-only (has-voted (proposal-id uint) (voter principal))
    (is-some (map-get? votes {proposal-id: proposal-id, voter: voter})))

;; Get bot position
(define-read-only (get-bot-position (bot-id uint))
    (default-to u0 (map-get? bot-positions bot-id)))

