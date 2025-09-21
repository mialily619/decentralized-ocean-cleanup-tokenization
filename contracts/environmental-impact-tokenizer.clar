;; Environmental Impact Tokenizer Smart Contract
;; Issues tokenized certificates for verified environmental impact,
;; manages funding distribution, and provides automated rewards

;; Token Definition - Impact Certificates
(define-fungible-token impact-certificate)

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-OWNER-ONLY (err u200))
(define-constant ERR-NOT-FOUND (err u201))
(define-constant ERR-ALREADY-EXISTS (err u202))
(define-constant ERR-INVALID-PARAMS (err u203))
(define-constant ERR-INSUFFICIENT-BALANCE (err u204))
(define-constant ERR-UNAUTHORIZED (err u205))
(define-constant ERR-NOT-VERIFIED (err u206))
(define-constant ERR-TRANSFER-FAILED (err u207))

;; Carbon offset multiplier (kg CO2 per kg plastic removed)
(define-constant CARBON-OFFSET-MULTIPLIER u2)
(define-constant CERTIFICATE-DECIMALS u1000000)
(define-constant MIN-FUNDING-AMOUNT u1000000) ;; 1 STX minimum

;; Data Variables
(define-data-var next-certificate-id uint u1)
(define-data-var next-funding-campaign-id uint u1)
(define-data-var total-certificates-issued uint u0)
(define-data-var total-funding-distributed uint u0)
(define-data-var reward-pool-balance uint u0)

;; Data Maps
(define-map impact-certificates
  { certificate-id: uint }
  {
    cleanup-operation-id: uint,
    recipient: principal,
    plastic-removed-kg: uint,
    carbon-offset-kg: uint,
    certificate-value: uint,
    issue-timestamp: uint,
    verified: bool,
    metadata-uri: (optional (string-ascii 200))
  }
)

(define-map funding-campaigns
  { campaign-id: uint }
  {
    creator: principal,
    target-amount: uint,
    raised-amount: uint,
    target-plastic-removal: uint,
    reward-per-kg: uint,
    start-block: uint,
    end-block: uint,
    status: (string-ascii 20),
    description: (string-ascii 500)
  }
)

(define-map campaign-contributions
  { campaign-id: uint, contributor: principal }
  {
    amount: uint,
    timestamp: uint,
    reward-claimed: bool
  }
)

(define-map milestone-rewards
  { cleanup-id: uint }
  {
    base-reward: uint,
    bonus-multiplier: uint,
    total-reward: uint,
    claimed: bool,
    claim-timestamp: (optional uint)
  }
)

(define-map organization-impact-scores
  { organization-id: uint }
  {
    total-certificates: uint,
    total-carbon-offset: uint,
    total-rewards-earned: uint,
    impact-score: uint,
    last-updated: uint
  }
)

(define-map carbon-credit-registry
  { credit-id: uint }
  {
    certificate-id: uint,
    carbon-tonnes: uint,
    issue-date: uint,
    retirement-date: (optional uint),
    retired-by: (optional principal),
    status: (string-ascii 20)
  }
)

;; Public Functions

;; Create a funding campaign
(define-public (create-funding-campaign
    (target-amount uint)
    (target-plastic-removal uint)
    (reward-per-kg uint)
    (duration-blocks uint)
    (description (string-ascii 500))
  )
  (let
    (
      (campaign-id (var-get next-funding-campaign-id))
      (caller tx-sender)
      (end-block (+ burn-block-height duration-blocks))
    )
    (asserts! (and (> target-amount u0) (> target-plastic-removal u0)) ERR-INVALID-PARAMS)
    (asserts! (> duration-blocks u0) ERR-INVALID-PARAMS)
    
    (map-set funding-campaigns
      {campaign-id: campaign-id}
      {
        creator: caller,
        target-amount: target-amount,
        raised-amount: u0,
        target-plastic-removal: target-plastic-removal,
        reward-per-kg: reward-per-kg,
        start-block: burn-block-height,
        end-block: end-block,
        status: "active",
        description: description
      }
    )
    
    (var-set next-funding-campaign-id (+ campaign-id u1))
    (ok campaign-id)
  )
)

;; Contribute to a funding campaign
(define-public (contribute-to-campaign (campaign-id uint) (amount uint))
  (let
    (
      (campaign (unwrap! (map-get? funding-campaigns {campaign-id: campaign-id}) ERR-NOT-FOUND))
      (caller tx-sender)
      (current-contribution (default-to {amount: u0, timestamp: u0, reward-claimed: false}
                                      (map-get? campaign-contributions {campaign-id: campaign-id, contributor: caller})))
    )
    (asserts! (>= amount MIN-FUNDING-AMOUNT) ERR-INVALID-PARAMS)
    (asserts! (is-eq (get status campaign) "active") ERR-INVALID-PARAMS)
    (asserts! (<= burn-block-height (get end-block campaign)) ERR-INVALID-PARAMS)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? amount caller (as-contract tx-sender)))
    
    ;; Update campaign
    (map-set funding-campaigns
      {campaign-id: campaign-id}
      (merge campaign {raised-amount: (+ (get raised-amount campaign) amount)})
    )
    
    ;; Update contribution
    (map-set campaign-contributions
      {campaign-id: campaign-id, contributor: caller}
      {
        amount: (+ (get amount current-contribution) amount),
        timestamp: burn-block-height,
        reward-claimed: false
      }
    )
    
    (ok true)
  )
)

;; Issue impact certificate for verified cleanup
(define-public (issue-impact-certificate
    (cleanup-operation-id uint)
    (recipient principal)
    (plastic-removed-kg uint)
    (metadata-uri (optional (string-ascii 200)))
  )
  (let
    (
      (certificate-id (var-get next-certificate-id))
      (carbon-offset (* plastic-removed-kg CARBON-OFFSET-MULTIPLIER))
      (certificate-value (* plastic-removed-kg CERTIFICATE-DECIMALS))
    )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (asserts! (> plastic-removed-kg u0) ERR-INVALID-PARAMS)
    
    ;; Mint impact certificate tokens
    (try! (ft-mint? impact-certificate certificate-value recipient))
    
    ;; Record certificate details
    (map-set impact-certificates
      {certificate-id: certificate-id}
      {
        cleanup-operation-id: cleanup-operation-id,
        recipient: recipient,
        plastic-removed-kg: plastic-removed-kg,
        carbon-offset-kg: carbon-offset,
        certificate-value: certificate-value,
        issue-timestamp: burn-block-height,
        verified: true,
        metadata-uri: metadata-uri
      }
    )
    
    ;; Update global stats
    (var-set next-certificate-id (+ certificate-id u1))
    (var-set total-certificates-issued (+ (var-get total-certificates-issued) u1))
    
    (ok certificate-id)
  )
)

;; Calculate and distribute milestone rewards
(define-public (distribute-milestone-reward
    (cleanup-id uint)
    (organization-id uint)
    (plastic-removed uint)
    (recipient principal)
  )
  (let
    (
      (base-reward (* plastic-removed u10000)) ;; Base reward calculation
      (bonus-multiplier (calculate-bonus-multiplier plastic-removed))
      (total-reward (* base-reward bonus-multiplier))
      (current-impact (default-to
                        {total-certificates: u0, total-carbon-offset: u0, total-rewards-earned: u0, impact-score: u0, last-updated: u0}
                        (map-get? organization-impact-scores {organization-id: organization-id})))
    )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (asserts! (is-none (map-get? milestone-rewards {cleanup-id: cleanup-id})) ERR-ALREADY-EXISTS)
    
    ;; Record reward details
    (map-set milestone-rewards
      {cleanup-id: cleanup-id}
      {
        base-reward: base-reward,
        bonus-multiplier: bonus-multiplier,
        total-reward: total-reward,
        claimed: false,
        claim-timestamp: none
      }
    )
    
    ;; Update organization impact score
    (map-set organization-impact-scores
      {organization-id: organization-id}
      (merge current-impact
        {
          total-certificates: (+ (get total-certificates current-impact) u1),
          total-carbon-offset: (+ (get total-carbon-offset current-impact) (* plastic-removed CARBON-OFFSET-MULTIPLIER)),
          total-rewards-earned: (+ (get total-rewards-earned current-impact) total-reward),
          impact-score: (calculate-impact-score organization-id),
          last-updated: burn-block-height
        }
      )
    )
    
    (ok total-reward)
  )
)

;; Claim milestone reward
(define-public (claim-milestone-reward (cleanup-id uint))
  (let
    (
      (reward-info (unwrap! (map-get? milestone-rewards {cleanup-id: cleanup-id}) ERR-NOT-FOUND))
      (caller tx-sender)
    )
    (asserts! (not (get claimed reward-info)) ERR-ALREADY-EXISTS)
    (asserts! (<= (get total-reward reward-info) (var-get reward-pool-balance)) ERR-INSUFFICIENT-BALANCE)
    
    ;; Transfer reward
    (try! (as-contract (stx-transfer? (get total-reward reward-info) tx-sender caller)))
    
    ;; Update reward status
    (map-set milestone-rewards
      {cleanup-id: cleanup-id}
      (merge reward-info 
        {
          claimed: true,
          claim-timestamp: (some burn-block-height)
        }
      )
    )
    
    ;; Update reward pool
    (var-set reward-pool-balance (- (var-get reward-pool-balance) (get total-reward reward-info)))
    (var-set total-funding-distributed (+ (var-get total-funding-distributed) (get total-reward reward-info)))
    
    (ok (get total-reward reward-info))
  )
)

;; Fund reward pool (owner only)
(define-public (fund-reward-pool (amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (asserts! (> amount u0) ERR-INVALID-PARAMS)
    
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set reward-pool-balance (+ (var-get reward-pool-balance) amount))
    (ok true)
  )
)

;; Transfer impact certificates
(define-public (transfer-certificates (amount uint) (recipient principal))
  (begin
    (asserts! (> amount u0) ERR-INVALID-PARAMS)
    (try! (ft-transfer? impact-certificate amount tx-sender recipient))
    (ok true)
  )
)

;; Retire carbon credits
(define-public (retire-carbon-credits (certificate-id uint))
  (let
    (
      (certificate (unwrap! (map-get? impact-certificates {certificate-id: certificate-id}) ERR-NOT-FOUND))
      (caller tx-sender)
      (credit-id (var-get next-certificate-id)) ;; Using as credit ID for simplicity
    )
    (asserts! (is-eq (get recipient certificate) caller) ERR-UNAUTHORIZED)
    (asserts! (get verified certificate) ERR-NOT-VERIFIED)
    
    (map-set carbon-credit-registry
      {credit-id: credit-id}
      {
        certificate-id: certificate-id,
        carbon-tonnes: (/ (get carbon-offset-kg certificate) u1000),
        issue-date: burn-block-height,
        retirement-date: (some burn-block-height),
        retired-by: (some caller),
        status: "retired"
      }
    )
    
    (ok credit-id)
  )
)

;; Read-only Functions

;; Get impact certificate details
(define-read-only (get-impact-certificate (certificate-id uint))
  (map-get? impact-certificates {certificate-id: certificate-id})
)

;; Get funding campaign details
(define-read-only (get-funding-campaign (campaign-id uint))
  (map-get? funding-campaigns {campaign-id: campaign-id})
)

;; Get campaign contribution
(define-read-only (get-campaign-contribution (campaign-id uint) (contributor principal))
  (map-get? campaign-contributions {campaign-id: campaign-id, contributor: contributor})
)

;; Get milestone reward info
(define-read-only (get-milestone-reward (cleanup-id uint))
  (map-get? milestone-rewards {cleanup-id: cleanup-id})
)

;; Get organization impact score
(define-read-only (get-organization-impact-score (organization-id uint))
  (map-get? organization-impact-scores {organization-id: organization-id})
)

;; Get carbon credit details
(define-read-only (get-carbon-credit (credit-id uint))
  (map-get? carbon-credit-registry {credit-id: credit-id})
)

;; Get certificate balance
(define-read-only (get-certificate-balance (account principal))
  (ft-get-balance impact-certificate account)
)

;; Get total supply of certificates
(define-read-only (get-certificate-total-supply)
  (ft-get-supply impact-certificate)
)

;; Get global statistics
(define-read-only (get-global-tokenizer-stats)
  {
    total-certificates-issued: (var-get total-certificates-issued),
    total-funding-distributed: (var-get total-funding-distributed),
    reward-pool-balance: (var-get reward-pool-balance),
    next-certificate-id: (var-get next-certificate-id),
    next-campaign-id: (var-get next-funding-campaign-id)
  }
)

;; Private Helper Functions

;; Calculate bonus multiplier based on cleanup size
(define-private (calculate-bonus-multiplier (plastic-removed uint))
  (if (>= plastic-removed u10000) ;; 10 tons or more
      u3
      (if (>= plastic-removed u5000) ;; 5 tons or more
          u2
          u1 ;; Base multiplier
      )
  )
)

;; Calculate organization impact score
(define-private (calculate-impact-score (organization-id uint))
  (let
    (
      (impact-data (default-to
                     {total-certificates: u0, total-carbon-offset: u0, total-rewards-earned: u0, impact-score: u0, last-updated: u0}
                     (map-get? organization-impact-scores {organization-id: organization-id})))
    )
    ;; Simple scoring algorithm: certificates * 100 + carbon offset
    (+ (* (get total-certificates impact-data) u100) (get total-carbon-offset impact-data))
  )
)
