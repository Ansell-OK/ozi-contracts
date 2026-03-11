;; OZI Reputation Contract  ozi-reputation.clar
;; Clarity 2 (Stacks 2.1+)
;;
;; Anchors artisan/client reputation scores on-chain.
;; The actual scoring happens off-chain in Django (ARS/CRS engine).
;; This contract stores a SHA-256 hash of the full score JSON (stored on IPFS),
;; providing immutable, verifiable proof of reputation at a given block.
;;
;; Read-only: anyone can verify a user's on-chain tier + score hash.
;; Write:     platform-only (score is computed off-chain, hash posted here).
;;
;; SECURITY NOTES:
;;   - Auth uses contract-caller = PLATFORM-PRINCIPAL (not tx-sender)
;;   - Hash stored as (buff 32)  immutable, no forgery possible
;;   - Tier is a uint (1=Bronze, 2=Silver, 3=Gold, 4=Platinum, 5=Elite)
;;   - No token transfers  read/write of reputation data only

;;  Principal Constants 
;; Must match the platform principal used in ozi-escrow.clar
(define-constant PLATFORM-PRINCIPAL 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM)

;;  Tier Constants 
(define-constant TIER-BRONZE   u1)
(define-constant TIER-SILVER   u2)
(define-constant TIER-GOLD     u3)
(define-constant TIER-PLATINUM u4)
(define-constant TIER-ELITE    u5)

;;  Error Codes 
(define-constant ERR-NOT-AUTHORIZED   (err u200))
(define-constant ERR-USER-NOT-FOUND   (err u201))
(define-constant ERR-INVALID-TIER     (err u202))
(define-constant ERR-INVALID-SCORE    (err u203))

;;  Data Maps 
;; Main reputation store  keyed by user principal
(define-map reputations
  { user: principal }
  {
    ;; Score hash = SHA-256 of full ARS/CRS JSON blob on IPFS
    ;; Allows anyone to verify the score by fetching IPFS content and hashing it
    score-hash:       (buff 32),

    ;; IPFS CID of the full score blob (as UTF-8 bytes for storage efficiency)
    ;; e.g. "bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi"
    ipfs-cid:         (string-ascii 64),

    ;; Tier: 1=Bronze, 2=Silver, 3=Gold, 4=Platinum, 5=Elite
    tier:             uint,

    ;; Total verified completed jobs (from off-chain engine)
    total-jobs:       uint,

    ;; ARS score * 100 as uint (e.g. score 4.75  stored as u475)
    ;; Avoids floating point, accurate to 2 decimal places
    ars-score-x100:   uint,

    ;; CRS score * 100
    crs-score-x100:   uint,

    ;; Block height when this was last updated
    last-updated:     uint,

    ;; Count of on-chain anchoring events
    update-count:     uint,
  }
)

;; Track total number of anchored users
(define-data-var total-anchored-users uint u0)

;;  Read-Only Functions 

(define-read-only (get-reputation (user principal))
  (map-get? reputations { user: user })
)

(define-read-only (get-tier (user principal))
  (match (map-get? reputations { user: user })
    rep (ok (get tier rep))
    ERR-USER-NOT-FOUND
  )
)

(define-read-only (get-score-hash (user principal))
  (match (map-get? reputations { user: user })
    rep (ok (get score-hash rep))
    ERR-USER-NOT-FOUND
  )
)

(define-read-only (get-tier-name (tier uint))
  ;; Returns a human-readable tier name as ASCII
  (if (is-eq tier TIER-ELITE)    "elite"
  (if (is-eq tier TIER-PLATINUM) "platinum"
  (if (is-eq tier TIER-GOLD)     "gold"
  (if (is-eq tier TIER-SILVER)   "silver"
  "bronze"))))
)

(define-read-only (is-gold-or-above (user principal))
  ;; Composable check  other contracts can call this to gate features
  (match (map-get? reputations { user: user })
    rep (>= (get tier rep) TIER-GOLD)
    false
  )
)

(define-read-only (get-total-anchored-users)
  (var-get total-anchored-users)
)

;;  Private Helpers 

(define-private (is-platform-caller)
  (is-eq contract-caller PLATFORM-PRINCIPAL)
)

(define-private (is-valid-tier (tier uint))
  (and (>= tier TIER-BRONZE) (<= tier TIER-ELITE))
)

;;  Public Functions 

;; update-reputation
;; Platform calls this after ARS/CRS recalculation to anchor new score on-chain.
;; The score-hash is SHA-256(JSON blob) where JSON is stored on IPFS at ipfs-cid.
;;
;; Parameters:
;;   user            the Stacks principal whose reputation is being anchored
;;   score-hash      SHA-256 of the full ARS/CRS JSON blob (32 bytes)
;;   ipfs-cid        IPFS CID string where the full JSON is stored
;;   tier            1(Bronze)..5(Elite)
;;   total-jobs      verified completed job count
;;   ars-score-x100  ARS score  100 (e.g. 4.75  475)
;;   crs-score-x100  CRS score  100
(define-public (update-reputation
    (user principal)
    (score-hash (buff 32))
    (ipfs-cid (string-ascii 64))
    (tier uint)
    (total-jobs uint)
    (ars-score-x100 uint)
    (crs-score-x100 uint)
  )
  (begin
    ;; Only platform may update
    (asserts! (is-platform-caller) ERR-NOT-AUTHORIZED)

    ;; Validate tier value
    (asserts! (is-valid-tier tier) ERR-INVALID-TIER)

    ;; Validate scores are in sane range (0500 represents 0.005.00)
    (asserts! (<= ars-score-x100 u500) ERR-INVALID-SCORE)
    (asserts! (<= crs-score-x100 u500) ERR-INVALID-SCORE)

    (let
      (
        ;; Increment update-count from existing record, or default to 1
        (prev-record    (map-get? reputations { user: user }))
        (is-new-user    (is-none prev-record))
        (prev-count     (default-to u0 (match prev-record rec (some (get update-count rec)) none)))
      )
      (map-set reputations
        { user: user }
        {
          score-hash:      score-hash,
          ipfs-cid:        ipfs-cid,
          tier:            tier,
          total-jobs:      total-jobs,
          ars-score-x100:  ars-score-x100,
          crs-score-x100:  crs-score-x100,
          last-updated:    block-height,
          update-count:    (+ prev-count u1),
        }
      )

      ;; Track unique users anchored
      (if is-new-user
        (var-set total-anchored-users (+ (var-get total-anchored-users) u1))
        true
      )

      (ok {
        user:           user,
        tier:           tier,
        ars-score-x100: ars-score-x100,
        crs-score-x100: crs-score-x100,
        block-anchored: block-height,
      })
    )
  )
)

;; batch-update-reputations
;; Update up to 10 users in a single transaction (gas efficient for daily anchoring).
;; Each tuple: { user, score-hash, ipfs-cid, tier, total-jobs, ars-score-x100, crs-score-x100 }
(define-public (batch-update-reputations
    (updates (list 10 {
      user:           principal,
      score-hash:     (buff 32),
      ipfs-cid:       (string-ascii 64),
      tier:           uint,
      total-jobs:     uint,
      ars-score-x100: uint,
      crs-score-x100: uint,
    }))
  )
  (begin
    (asserts! (is-platform-caller) ERR-NOT-AUTHORIZED)
    (ok (map process-reputation-update updates))
  )
)

;; Helper for batch  applies a single update (called via map)
(define-private (process-reputation-update
    (update {
      user:           principal,
      score-hash:     (buff 32),
      ipfs-cid:       (string-ascii 64),
      tier:           uint,
      total-jobs:     uint,
      ars-score-x100: uint,
      crs-score-x100: uint,
    })
  )
  (let
    (
      (user           (get user update))
      (tier           (get tier update))
      (prev-record    (map-get? reputations { user: user }))
      (is-new-user    (is-none prev-record))
      (prev-count     (default-to u0
                        (match prev-record
                          rec (some (get update-count rec))
                          none
                        )))
    )
    ;; Skip invalid tiers/scores silently (batch should not abort entire batch for one bad entry)
    (if (and (is-valid-tier tier)
             (<= (get ars-score-x100 update) u500)
             (<= (get crs-score-x100 update) u500))
      (begin
        (map-set reputations
          { user: user }
          {
            score-hash:      (get score-hash update),
            ipfs-cid:        (get ipfs-cid update),
            tier:            tier,
            total-jobs:      (get total-jobs update),
            ars-score-x100:  (get ars-score-x100 update),
            crs-score-x100:  (get crs-score-x100 update),
            last-updated:    block-height,
            update-count:    (+ prev-count u1),
          }
        )
        (if is-new-user
          (var-set total-anchored-users (+ (var-get total-anchored-users) u1))
          true
        )
        true
      )
      false  ;; Invalid entry  skip
    )
  )
)
