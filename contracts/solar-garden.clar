;; Solar Garden Investment Smart Contract
;; Tokenized community solar garden investment platform

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_OWNER (err u100))
(define-constant ERR_INSUFFICIENT_BALANCE (err u101))
(define-constant ERR_INVALID_AMOUNT (err u102))
(define-constant ERR_NOT_FOUND (err u103))
(define-constant ERR_UNAUTHORIZED (err u104))
(define-constant ERR_CONTRACT_PAUSED (err u105))
(define-constant ERR_MIN_INVESTMENT (err u106))
(define-constant ERR_DISTRIBUTION_FAILED (err u107))

;; Minimum investment amount in microSTX (1 STX = 1,000,000 microSTX)
(define-constant MIN_INVESTMENT u1000000)

;; Token supply cap (100 million tokens with 6 decimal places)
(define-constant MAX_TOKEN_SUPPLY u100000000000000)

;; Distribution percentages (basis points: 10000 = 100%)
(define-constant ENERGY_CREDIT_PERCENTAGE u7000)  ;; 70%
(define-constant MAINTENANCE_PERCENTAGE u2000)    ;; 20%
(define-constant PLATFORM_FEE_PERCENTAGE u1000)   ;; 10%

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var total-token-supply uint u0)
(define-data-var total-stx-invested uint u0)
(define-data-var maintenance-reserve uint u0)
(define-data-var platform-fees uint u0)
(define-data-var current-token-price uint u1000000) ;; 1 STX per token initially
(define-data-var last-distribution-time uint u0)
(define-data-var total-energy-credits-distributed uint u0)

;; Data Maps
(define-map token-balances principal uint)
(define-map stx-contributions principal uint)
(define-map investor-registry principal {
    total-invested: uint,
    tokens-owned: uint,
    last-claim-time: uint,
    total-claims: uint
})

(define-map energy-production-records uint {
    period: uint,
    energy-produced: uint,
    credits-value: uint,
    distribution-complete: bool
})

(define-map governance-proposals uint {
    proposer: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    votes-for: uint,
    votes-against: uint,
    voting-end: uint,
    executed: bool
})

(define-data-var proposal-counter uint u0)

;; Token Functions (Fungible Token Implementation)

(define-private (mint-tokens (recipient principal) (amount uint))
    (let ((current-supply (var-get total-token-supply))
          (new-supply (+ current-supply amount)))
        (asserts! (<= new-supply MAX_TOKEN_SUPPLY) ERR_INVALID_AMOUNT)
        (var-set total-token-supply new-supply)
        (map-set token-balances recipient 
            (+ (default-to u0 (map-get? token-balances recipient)) amount))
        (ok amount)))

(define-private (burn-tokens (owner principal) (amount uint))
    (let ((owner-balance (default-to u0 (map-get? token-balances owner)))
          (current-supply (var-get total-token-supply)))
        (asserts! (>= owner-balance amount) ERR_INSUFFICIENT_BALANCE)
        (var-set total-token-supply (- current-supply amount))
        (map-set token-balances owner (- owner-balance amount))
        (ok amount)))

(define-read-only (get-token-balance (owner principal))
    (default-to u0 (map-get? token-balances owner)))

(define-read-only (get-total-supply)
    (var-get total-token-supply))

;; Investment Functions

(define-public (invest (amount uint))
    (let ((investor tx-sender)
          (token-price (var-get current-token-price))
          (tokens-to-mint (/ (* amount u1000000) token-price)))
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (>= amount MIN_INVESTMENT) ERR_MIN_INVESTMENT)
        (asserts! (> tokens-to-mint u0) ERR_INVALID_AMOUNT)
        
        ;; Transfer STX from investor
        (try! (stx-transfer? amount investor (as-contract tx-sender)))
        
        ;; Update investment tracking
        (var-set total-stx-invested (+ (var-get total-stx-invested) amount))
        (map-set stx-contributions investor 
            (+ (default-to u0 (map-get? stx-contributions investor)) amount))
        
        ;; Mint tokens
        (try! (mint-tokens investor tokens-to-mint))
        
        ;; Update investor registry
        (let ((existing-record (default-to {
                total-invested: u0,
                tokens-owned: u0,
                last-claim-time: u0,
                total-claims: u0
            } (map-get? investor-registry investor))))
            (map-set investor-registry investor {
                total-invested: (+ (get total-invested existing-record) amount),
                tokens-owned: (+ (get tokens-owned existing-record) tokens-to-mint),
                last-claim-time: (get last-claim-time existing-record),
                total-claims: (get total-claims existing-record)
            }))
        
        (ok tokens-to-mint)))

(define-public (withdraw-investment (token-amount uint))
    (let ((investor tx-sender)
          (investor-tokens (get-token-balance investor))
          (token-price (var-get current-token-price))
          (stx-to-return (/ (* token-amount token-price) u1000000)))
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (>= investor-tokens token-amount) ERR_INSUFFICIENT_BALANCE)
        (asserts! (> stx-to-return u0) ERR_INVALID_AMOUNT)
        
        ;; Burn tokens
        (try! (burn-tokens investor token-amount))
        
        ;; Transfer STX back to investor
        (try! (as-contract (stx-transfer? stx-to-return tx-sender investor)))
        
        ;; Update tracking
        (var-set total-stx-invested (- (var-get total-stx-invested) stx-to-return))
        
        (ok stx-to-return)))

;; Energy Credit Distribution

(define-public (record-energy-production (period uint) (energy-produced uint) (credits-value uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_OWNER)
        (asserts! (> energy-produced u0) ERR_INVALID_AMOUNT)
        (asserts! (> credits-value u0) ERR_INVALID_AMOUNT)
        
        (map-set energy-production-records period {
            period: period,
            energy-produced: energy-produced,
            credits-value: credits-value,
            distribution-complete: false
        })
        
        (ok true)))

(define-public (distribute-energy-credits (period uint))
    (let ((production-record (unwrap! (map-get? energy-production-records period) ERR_NOT_FOUND))
          (credits-value (get credits-value production-record))
          (total-supply (var-get total-token-supply)))
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_OWNER)
        (asserts! (not (get distribution-complete production-record)) ERR_DISTRIBUTION_FAILED)
        (asserts! (> total-supply u0) ERR_INVALID_AMOUNT)
        
        ;; Calculate distribution amounts
        (let ((energy-credits-pool (/ (* credits-value ENERGY_CREDIT_PERCENTAGE) u10000))
              (maintenance-amount (/ (* credits-value MAINTENANCE_PERCENTAGE) u10000))
              (platform-fee (/ (* credits-value PLATFORM_FEE_PERCENTAGE) u10000)))
            
            ;; Update reserves
            (var-set maintenance-reserve (+ (var-get maintenance-reserve) maintenance-amount))
            (var-set platform-fees (+ (var-get platform-fees) platform-fee))
            (var-set total-energy-credits-distributed 
                (+ (var-get total-energy-credits-distributed) energy-credits-pool))
            (var-set last-distribution-time block-height)
            
            ;; Mark distribution as complete
            (map-set energy-production-records period 
                (merge production-record { distribution-complete: true }))
            
            (ok energy-credits-pool))))

(define-public (claim-energy-credits (period uint))
    (let ((investor tx-sender)
          (production-record (unwrap! (map-get? energy-production-records period) ERR_NOT_FOUND))
          (investor-tokens (get-token-balance investor))
          (total-supply (var-get total-token-supply)))
        (asserts! (get distribution-complete production-record) ERR_DISTRIBUTION_FAILED)
        (asserts! (> investor-tokens u0) ERR_INSUFFICIENT_BALANCE)
        (asserts! (> total-supply u0) ERR_INVALID_AMOUNT)
        
        (let ((credits-value (get credits-value production-record))
              (energy-credits-pool (/ (* credits-value ENERGY_CREDIT_PERCENTAGE) u10000))
              (investor-share (/ (* energy-credits-pool investor-tokens) total-supply)))
            
            ;; Transfer investor's share
            (try! (as-contract (stx-transfer? investor-share tx-sender investor)))
            
            ;; Update investor record
            (let ((investor-record (unwrap! (map-get? investor-registry investor) ERR_NOT_FOUND)))
                (map-set investor-registry investor 
                    (merge investor-record {
                        last-claim-time: block-height,
                        total-claims: (+ (get total-claims investor-record) investor-share)
                    })))
            
            (ok investor-share))))

;; Governance Functions

(define-public (create-proposal (title (string-ascii 100)) (description (string-ascii 500)))
    (let ((proposal-id (+ (var-get proposal-counter) u1))
          (proposer tx-sender)
          (voting-end (+ block-height u1008))) ;; ~7 days
        (asserts! (> (get-token-balance proposer) u0) ERR_UNAUTHORIZED)
        
        (map-set governance-proposals proposal-id {
            proposer: proposer,
            title: title,
            description: description,
            votes-for: u0,
            votes-against: u0,
            voting-end: voting-end,
            executed: false
        })
        
        (var-set proposal-counter proposal-id)
        (ok proposal-id)))

(define-public (vote-on-proposal (proposal-id uint) (vote-for bool))
    (let ((proposal (unwrap! (map-get? governance-proposals proposal-id) ERR_NOT_FOUND))
          (voter tx-sender)
          (voting-power (get-token-balance voter)))
        (asserts! (> voting-power u0) ERR_UNAUTHORIZED)
        (asserts! (< block-height (get voting-end proposal)) ERR_INVALID_AMOUNT)
        
        (if vote-for
            (map-set governance-proposals proposal-id 
                (merge proposal { votes-for: (+ (get votes-for proposal) voting-power) }))
            (map-set governance-proposals proposal-id 
                (merge proposal { votes-against: (+ (get votes-against proposal) voting-power) })))
        
        (ok true)))

;; Administrative Functions

(define-public (pause-contract)
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_OWNER)
        (var-set contract-paused true)
        (ok true)))

(define-public (unpause-contract)
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_OWNER)
        (var-set contract-paused false)
        (ok true)))

(define-public (update-token-price (new-price uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_OWNER)
        (asserts! (> new-price u0) ERR_INVALID_AMOUNT)
        (var-set current-token-price new-price)
        (ok new-price)))

(define-public (withdraw-platform-fees (recipient principal))
    (let ((fee-amount (var-get platform-fees)))
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_OWNER)
        (asserts! (> fee-amount u0) ERR_INSUFFICIENT_BALANCE)
        
        (var-set platform-fees u0)
        (try! (as-contract (stx-transfer? fee-amount tx-sender recipient)))
        (ok fee-amount)))

;; Read-only Functions

(define-read-only (get-investor-info (investor principal))
    (map-get? investor-registry investor))

(define-read-only (get-contract-stats)
    {
        total-supply: (var-get total-token-supply),
        total-invested: (var-get total-stx-invested),
        token-price: (var-get current-token-price),
        maintenance-reserve: (var-get maintenance-reserve),
        platform-fees: (var-get platform-fees),
        last-distribution: (var-get last-distribution-time),
        total-distributed: (var-get total-energy-credits-distributed),
        contract-paused: (var-get contract-paused)
    })

(define-read-only (get-energy-record (period uint))
    (map-get? energy-production-records period))

(define-read-only (get-proposal (proposal-id uint))
    (map-get? governance-proposals proposal-id))


;; title: solar-garden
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

