;; Stellar Stage Appreciation Protocol
;; A decentralized gratitude platform for vocal artists

;; Constants
(define-constant protocol-administrator tx-sender)
(define-constant err-admin-restricted (err u100))
(define-constant err-entity-missing (err u101))
(define-constant err-duplicate-entry (err u102))
(define-constant err-funds-shortage (err u103))
(define-constant err-value-rejected (err u104))
(define-constant err-access-denied (err u105))
(define-constant err-artist-dormant (err u106))
(define-constant err-self-appreciation (err u107))
(define-constant err-ratio-exceeded (err u108))

;; Minimum appreciation amount (0.1 STX)
(define-constant baseline-appreciation u100000)

;; Protocol commission percentage (5%)
(define-data-var commission-ratio uint u5)

;; Data Variables
(define-data-var cumulative-appreciations uint u0)
(define-data-var protocol-treasury uint u0)

;; Data Maps
(define-map vocal-artists 
  principal 
  {
    stage-name: (string-ascii 50),
    lifetime-earnings: uint,
    appreciation-tally: uint,
    performing: bool,
    debut-block: uint
  }
)

(define-map artist-acclaim
  principal
  {
    cumulative-score: uint,
    review-count: uint,
    mean-score: uint
  }
)

(define-map appreciations
  uint
  {
    patron: principal,
    artist: principal,
    value: uint,
    note: (optional (string-utf8 200)),
    block-recorded: uint,
    score: uint
  }
)

(define-map patron-ledger
  {patron: principal, sequence: uint}
  uint
)

(define-map artist-appreciation-ledger
  {artist: principal, sequence: uint}
  uint
)

(define-map claimable-funds
  principal
  uint
)

;; Read-only functions
(define-read-only (fetch-artist (artist principal))
  (map-get? vocal-artists artist)
)

(define-read-only (fetch-artist-acclaim (artist principal))
  (map-get? artist-acclaim artist)
)

(define-read-only (fetch-appreciation (appreciation-id uint))
  (map-get? appreciations appreciation-id)
)

(define-read-only (fetch-claimable-funds (artist principal))
  (default-to u0 (map-get? claimable-funds artist))
)

(define-read-only (fetch-protocol-metrics)
  (ok {
    total-appreciations: (var-get cumulative-appreciations),
    treasury-balance: (var-get protocol-treasury),
    commission-rate: (var-get commission-ratio)
  })
)

(define-read-only (compute-commission (value uint))
  (/ (* value (var-get commission-ratio)) u100)
)

(define-read-only (fetch-patron-appreciation-id (patron principal) (sequence uint))
  (map-get? patron-ledger {patron: patron, sequence: sequence})
)

(define-read-only (fetch-artist-appreciation-id (artist principal) (sequence uint))
  (map-get? artist-appreciation-ledger {artist: artist, sequence: sequence})
)

(define-read-only (is-artist-performing (artist principal))
  (match (map-get? vocal-artists artist)
    artist-record (ok (get performing artist-record))
    (ok false)
  )
)

;; Public functions
(define-public (enroll-artist (stage-name (string-ascii 50)))
  (let
    (
      (invoker tx-sender)
    )
    (asserts! (is-none (map-get? vocal-artists invoker)) err-duplicate-entry)
    (asserts! (> (len stage-name) u0) err-value-rejected)
    (ok (map-set vocal-artists invoker {
      stage-name: stage-name,
      lifetime-earnings: u0,
      appreciation-tally: u0,
      performing: true,
      debut-block: block-height
    }))
  )
)

(define-public (toggle-artist-availability (performing bool))
  (let
    (
      (invoker tx-sender)
      (artist-record (unwrap! (map-get? vocal-artists invoker) err-entity-missing))
    )
    (ok (map-set vocal-artists invoker 
      (merge artist-record {performing: performing})
    ))
  )
)

(define-public (express-appreciation (artist principal) (value uint) (score uint) (note (optional (string-utf8 200))))
  (let
    (
      (patron tx-sender)
      (appreciation-id (var-get cumulative-appreciations))
      (artist-record (unwrap! (map-get? vocal-artists artist) err-entity-missing))
      (commission (compute-commission value))
      (artist-share (- value commission))
      (existing-funds (fetch-claimable-funds artist))
      (patron-record (map-get? vocal-artists patron))
      (patron-appreciation-tally (match patron-record
        record (get appreciation-tally record)
        u0))
    )
    ;; Validations
    (asserts! (not (is-eq patron artist)) err-self-appreciation)
    (asserts! (get performing artist-record) err-artist-dormant)
    (asserts! (>= value baseline-appreciation) err-value-rejected)
    (asserts! (and (>= score u1) (<= score u5)) err-ratio-exceeded)
    
    ;; Transfer STX
    (try! (stx-transfer? value patron (as-contract tx-sender)))
    
    ;; Record appreciation
    (map-set appreciations appreciation-id {
      patron: patron,
      artist: artist,
      value: value,
      note: note,
      block-recorded: block-height,
      score: score
    })
    
    ;; Update patron ledger
    (map-set patron-ledger {patron: patron, sequence: patron-appreciation-tally} appreciation-id)
    
    ;; Update artist ledger
    (map-set artist-appreciation-ledger 
      {artist: artist, sequence: (get appreciation-tally artist-record)} 
      appreciation-id
    )
    
    ;; Update artist record
    (map-set vocal-artists artist 
      (merge artist-record {
        lifetime-earnings: (+ (get lifetime-earnings artist-record) value),
        appreciation-tally: (+ (get appreciation-tally artist-record) u1)
      })
    )
    
    ;; Update claimable funds
    (map-set claimable-funds artist (+ existing-funds artist-share))
    
    ;; Update protocol treasury
    (var-set protocol-treasury (+ (var-get protocol-treasury) commission))
    
    ;; Update acclaim
    (refresh-acclaim artist score)
    
    ;; Increment appreciation counter
    (var-set cumulative-appreciations (+ appreciation-id u1))
    
    (ok appreciation-id)
  )
)

(define-private (refresh-acclaim (artist principal) (new-score uint))
  (let
    (
      (current-acclaim (default-to 
        {cumulative-score: u0, review-count: u0, mean-score: u0}
        (map-get? artist-acclaim artist)))
      (updated-cumulative (+ (get cumulative-score current-acclaim) new-score))
      (updated-reviews (+ (get review-count current-acclaim) u1))
      (updated-mean (/ updated-cumulative updated-reviews))
    )
    (map-set artist-acclaim artist {
      cumulative-score: updated-cumulative,
      review-count: updated-reviews,
      mean-score: updated-mean
    })
  )
)

(define-public (claim-earnings)
  (let
    (
      (artist tx-sender)
      (funds (fetch-claimable-funds artist))
    )
    (asserts! (> funds u0) err-funds-shortage)
    (asserts! (is-some (map-get? vocal-artists artist)) err-entity-missing)
    
    ;; Reset funds
    (map-set claimable-funds artist u0)
    
    ;; Transfer STX from contract to artist
    (try! (as-contract (stx-transfer? funds tx-sender artist)))
    
    (ok funds)
  )
)

(define-public (claim-treasury)
  (let
    (
      (treasury (var-get protocol-treasury))
    )
    (asserts! (is-eq tx-sender protocol-administrator) err-admin-restricted)
    (asserts! (> treasury u0) err-funds-shortage)
    
    ;; Reset treasury
    (var-set protocol-treasury u0)
    
    ;; Transfer to administrator
    (try! (as-contract (stx-transfer? treasury tx-sender protocol-administrator)))
    
    (ok treasury)
  )
)

(define-public (modify-commission-ratio (new-ratio uint))
  (begin
    (asserts! (is-eq tx-sender protocol-administrator) err-admin-restricted)
    (asserts! (<= new-ratio u20) err-ratio-exceeded)
    (ok (var-set commission-ratio new-ratio))
  )
)

;; Batch appreciation function for multiple artists
(define-public (express-bulk-appreciation 
  (artists-list (list 10 principal)) 
  (values-list (list 10 uint))
  (scores-list (list 10 uint)))
  (let
    (
      (outcomes (map bulk-appreciation-executor artists-list values-list scores-list))
    )
    (ok outcomes)
  )
)

(define-private (bulk-appreciation-executor (artist principal) (value uint) (score uint))
  (match (express-appreciation artist value score none)
    success true
    error false
  )
)

;; Get artist leaderboard data
(define-read-only (fetch-artist-profile (artist principal))
  (let
    (
      (artist-record (map-get? vocal-artists artist))
      (acclaim-record (map-get? artist-acclaim artist))
    )
    (ok {
      artist-details: artist-record,
      acclaim: acclaim-record,
      pending-funds: (fetch-claimable-funds artist)
    })
  )
)