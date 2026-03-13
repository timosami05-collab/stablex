;; StableX Core Contract - Cross-Border Stablecoin Settlement
;; Multi-currency smart swaps with automated market making

;; ==============================================
;; ERROR CODES
;; ==============================================

(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-INVALID-AMOUNT (err u101))
(define-constant ERR-INSUFFICIENT-BALANCE (err u102))
(define-constant ERR-POOL-NOT-FOUND (err u103))
(define-constant ERR-INSUFFICIENT-LIQUIDITY (err u104))
(define-constant ERR-SLIPPAGE-TOO-HIGH (err u105))
(define-constant ERR-INVALID-TOKEN (err u106))
(define-constant ERR-CONTRACT-PAUSED (err u107))
(define-constant ERR-INVALID-FEE (err u108))
(define-constant ERR-ZERO-AMOUNT (err u109))
(define-constant ERR-SAME-TOKEN (err u110))
(define-constant ERR-INSUFFICIENT-LP-TOKENS (err u111))

;; ==============================================
;; CONSTANTS
;; ==============================================

(define-constant CONTRACT-OWNER tx-sender)
(define-constant FEE-DENOMINATOR u10000) ;; 100% = 10000, 0.3% = 30
(define-constant MIN-LIQUIDITY u1000)
(define-constant MAX-SWAP-FEE u1000) ;; 10% maximum
(define-constant PRECISION u1000000) ;; 6 decimal precision

;; ==============================================
;; DATA VARIABLES
;; ==============================================

(define-data-var contract-paused bool false)
(define-data-var swap-fee uint u30) ;; 0.3% default
(define-data-var protocol-fee-share uint u3000) ;; 30% of fees to protocol
(define-data-var total-pools uint u0)

;; ==============================================
;; DATA MAPS
;; ==============================================

;; User token balances
(define-map user-balances
  { user: principal, token: (string-ascii 10) }
  { balance: uint }
)

;; Liquidity pools - stores token reserves
(define-map pools
  { token-a: (string-ascii 10), token-b: (string-ascii 10) }
  {
    reserve-a: uint,
    reserve-b: uint,
    total-lp-tokens: uint,
    fee-reserve-a: uint,
    fee-reserve-b: uint
  }
)

;; LP token balances
(define-map lp-balances
  { user: principal, token-a: (string-ascii 10), token-b: (string-ascii 10) }
  { balance: uint }
)

;; Token metadata
(define-map token-info
  { token: (string-ascii 10) }
  {
    name: (string-ascii 50),
    decimals: uint,
    active: bool
  }
)

;; Oracle prices (simulated for demo)
(define-map oracle-prices
  { token: (string-ascii 10) }
  { price: uint, last-update: uint }
)

;; User swap history
(define-map swap-history
  { user: principal, swap-id: uint }
  {
    token-in: (string-ascii 10),
    token-out: (string-ascii 10),
    amount-in: uint,
    amount-out: uint,
    timestamp: uint
  }
)

(define-data-var next-swap-id uint u1)

;; ==============================================
;; AUTHORIZATION FUNCTIONS
;; ==============================================

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)


;; ==============================================
;; TOKEN MANAGEMENT FUNCTIONS
;; ==============================================

;; Initialize supported tokens
(define-public (initialize-token (token (string-ascii 10)) (name (string-ascii 50)) (decimals uint))
  (begin
    (asserts! (is-owner) ERR-UNAUTHORIZED)
    (ok (map-set token-info
      { token: token }
      {
        name: name,
        decimals: decimals,
        active: true
      }
    ))
  )
)

;; Check if token is supported
(define-private (is-valid-token (token (string-ascii 10)))
  (match (map-get? token-info { token: token })
    token-data (get active token-data)
    false
  )
)

;; ==============================================
;; BALANCE MANAGEMENT FUNCTIONS
;; ==============================================

;; Deposit tokens to the platform
(define-public (deposit (token (string-ascii 10)) (amount uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-token token) ERR-INVALID-TOKEN)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    
    (let (
      (current-balance (get-user-balance tx-sender token))
    )
      (map-set user-balances
        { user: tx-sender, token: token }
        { balance: (+ current-balance amount) }
      )
      (ok amount)
    )
  )
)

;; Withdraw tokens from the platform
(define-public (withdraw (token (string-ascii 10)) (amount uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-token token) ERR-INVALID-TOKEN)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    
    (let (
      (current-balance (get-user-balance tx-sender token))
    )
      (asserts! (>= current-balance amount) ERR-INSUFFICIENT-BALANCE)
      (map-set user-balances
        { user: tx-sender, token: token }
        { balance: (- current-balance amount) }
      )
      (ok amount)
    )
  )
)

;; Get user balance for a token
(define-read-only (get-user-balance (user principal) (token (string-ascii 10)))
  (match (map-get? user-balances { user: user, token: token })
    balance-data (get balance balance-data)
    u0
  )
)

;; ==============================================
;; LIQUIDITY POOL FUNCTIONS
;; ==============================================

;; Create or add to liquidity pool
(define-public (add-liquidity (token-a (string-ascii 10)) (token-b (string-ascii 10)) (amount-a uint) (amount-b uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-token token-a) ERR-INVALID-TOKEN)
    (asserts! (is-valid-token token-b) ERR-INVALID-TOKEN)
    (asserts! (not (is-eq token-a token-b)) ERR-SAME-TOKEN)
    (asserts! (and (> amount-a u0) (> amount-b u0)) ERR-ZERO-AMOUNT)
    
    (let (
      (ordered-tokens (order-tokens token-a token-b))
      (token-x (get token-a ordered-tokens))
      (token-y (get token-b ordered-tokens))
      (amount-x (if (is-eq token-a token-x) amount-a amount-b))
      (amount-y (if (is-eq token-a token-x) amount-b amount-a))
      (pool-data (get-pool-info token-x token-y))
      (user-balance-x (get-user-balance tx-sender token-x))
      (user-balance-y (get-user-balance tx-sender token-y))
    )
      (asserts! (>= user-balance-x amount-x) ERR-INSUFFICIENT-BALANCE)
      (asserts! (>= user-balance-y amount-y) ERR-INSUFFICIENT-BALANCE)
      
      (let (
        (reserve-x (get reserve-a pool-data))
        (reserve-y (get reserve-b pool-data))
        (total-supply (get total-lp-tokens pool-data))
        (lp-tokens-to-mint 
          (if (is-eq total-supply u0)
            ;; First liquidity provision
            (- (* amount-x amount-y) MIN-LIQUIDITY)
            ;; Subsequent liquidity provision
            (min 
              (/ (* amount-x total-supply) reserve-x)
              (/ (* amount-y total-supply) reserve-y)
            )
          )
        )
      )
        (asserts! (> lp-tokens-to-mint u0) ERR-INSUFFICIENT-LIQUIDITY)
        
        ;; Update user balances
        (map-set user-balances
          { user: tx-sender, token: token-x }
          { balance: (- user-balance-x amount-x) }
        )
        (map-set user-balances
          { user: tx-sender, token: token-y }
          { balance: (- user-balance-y amount-y) }
        )
        
        ;; Update pool reserves
        (map-set pools
          { token-a: token-x, token-b: token-y }
          {
            reserve-a: (+ reserve-x amount-x),
            reserve-b: (+ reserve-y amount-y),
            total-lp-tokens: (+ total-supply lp-tokens-to-mint),
            fee-reserve-a: (get fee-reserve-a pool-data),
            fee-reserve-b: (get fee-reserve-b pool-data)
          }
        )
        
        ;; Update LP balance
        (let (
          (current-lp-balance (get-lp-balance tx-sender token-x token-y))
        )
          (map-set lp-balances
            { user: tx-sender, token-a: token-x, token-b: token-y }
            { balance: (+ current-lp-balance lp-tokens-to-mint) }
          )
        )
        
        (if (is-eq total-supply u0)
          (var-set total-pools (+ (var-get total-pools) u1))
          true
        )
        
        (ok lp-tokens-to-mint)
      )
    )
  )
)

;; Remove liquidity from pool
(define-public (remove-liquidity (token-a (string-ascii 10)) (token-b (string-ascii 10)) (lp-tokens uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-token token-a) ERR-INVALID-TOKEN)
    (asserts! (is-valid-token token-b) ERR-INVALID-TOKEN)
    (asserts! (> lp-tokens u0) ERR-ZERO-AMOUNT)
    
    (let (
      (ordered-tokens (order-tokens token-a token-b))
      (token-x (get token-a ordered-tokens))
      (token-y (get token-b ordered-tokens))
      (pool-data (get-pool-info token-x token-y))
      (user-lp-balance (get-lp-balance tx-sender token-x token-y))
    )
      (asserts! (>= user-lp-balance lp-tokens) ERR-INSUFFICIENT-LP-TOKENS)
      
      (let (
        (reserve-x (get reserve-a pool-data))
        (reserve-y (get reserve-b pool-data))
        (total-supply (get total-lp-tokens pool-data))
        (amount-x (/ (* lp-tokens reserve-x) total-supply))
        (amount-y (/ (* lp-tokens reserve-y) total-supply))
        (user-balance-x (get-user-balance tx-sender token-x))
        (user-balance-y (get-user-balance tx-sender token-y))
      )
        ;; Update LP balance
        (map-set lp-balances
          { user: tx-sender, token-a: token-x, token-b: token-y }
          { balance: (- user-lp-balance lp-tokens) }
        )
        
        ;; Update pool reserves
        (map-set pools
          { token-a: token-x, token-b: token-y }
          {
            reserve-a: (- reserve-x amount-x),
            reserve-b: (- reserve-y amount-y),
            total-lp-tokens: (- total-supply lp-tokens),
            fee-reserve-a: (get fee-reserve-a pool-data),
            fee-reserve-b: (get fee-reserve-b pool-data)
          }
        )
        
        ;; Update user balances
        (map-set user-balances
          { user: tx-sender, token: token-x }
          { balance: (+ user-balance-x amount-x) }
        )
        (map-set user-balances
          { user: tx-sender, token: token-y }
          { balance: (+ user-balance-y amount-y) }
        )
        
        (ok { amount-a: amount-x, amount-b: amount-y })
      )
    )
  )
)

;; ==============================================
;; SWAP FUNCTIONS
;; ==============================================

;; Execute token swap
(define-public (execute-swap (token-in (string-ascii 10)) (token-out (string-ascii 10)) (amount-in uint) (min-amount-out uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-token token-in) ERR-INVALID-TOKEN)
    (asserts! (is-valid-token token-out) ERR-INVALID-TOKEN)
    (asserts! (not (is-eq token-in token-out)) ERR-SAME-TOKEN)
    (asserts! (> amount-in u0) ERR-ZERO-AMOUNT)
    
    (let (
      (user-balance-in (get-user-balance tx-sender token-in))
      (swap-quote (calculate-swap-amount token-in token-out amount-in))
      (amount-out (get amount-out swap-quote))
      (fee-amount (get fee-amount swap-quote))
    )
      (asserts! (>= user-balance-in amount-in) ERR-INSUFFICIENT-BALANCE)
      (asserts! (>= amount-out min-amount-out) ERR-SLIPPAGE-TOO-HIGH)
      
      (let (
        (ordered-tokens (order-tokens token-in token-out))
        (token-x (get token-a ordered-tokens))
        (token-y (get token-b ordered-tokens))
        (is-forward-swap (is-eq token-in token-x))
        (pool-data (get-pool-info token-x token-y))
        (user-balance-out (get-user-balance tx-sender token-out))
      )
        (asserts! (> (get reserve-a pool-data) u0) ERR-POOL-NOT-FOUND)
        (asserts! (> (get reserve-b pool-data) u0) ERR-POOL-NOT-FOUND)
        
        ;; Update user balances
        (map-set user-balances
          { user: tx-sender, token: token-in }
          { balance: (- user-balance-in amount-in) }
        )
        (map-set user-balances
          { user: tx-sender, token: token-out }
          { balance: (+ user-balance-out amount-out) }
        )
        
        ;; Update pool reserves
        (if is-forward-swap
          (map-set pools
            { token-a: token-x, token-b: token-y }
            {
              reserve-a: (+ (get reserve-a pool-data) amount-in),
              reserve-b: (- (get reserve-b pool-data) amount-out),
              total-lp-tokens: (get total-lp-tokens pool-data),
              fee-reserve-a: (+ (get fee-reserve-a pool-data) fee-amount),
              fee-reserve-b: (get fee-reserve-b pool-data)
            }
          )
          (map-set pools
            { token-a: token-x, token-b: token-y }
            {
              reserve-a: (- (get reserve-a pool-data) amount-out),
              reserve-b: (+ (get reserve-b pool-data) amount-in),
              total-lp-tokens: (get total-lp-tokens pool-data),
              fee-reserve-a: (get fee-reserve-a pool-data),
              fee-reserve-b: (+ (get fee-reserve-b pool-data) fee-amount)
            }
          )
        )
        
        ;; Record swap history
        (let (
          (swap-id (var-get next-swap-id))
        )
          (map-set swap-history
            { user: tx-sender, swap-id: swap-id }
            {
              token-in: token-in,
              token-out: token-out,
              amount-in: amount-in,
              amount-out: amount-out,
              timestamp: stacks-block-height
            }
          )
          (var-set next-swap-id (+ swap-id u1))
        )
        
        (ok { amount-out: amount-out, fee-paid: fee-amount })
      )
    )
  )
)

;; Calculate swap amounts (constant product formula)
(define-read-only (calculate-swap-amount (token-in (string-ascii 10)) (token-out (string-ascii 10)) (amount-in uint))
  (let (
    (ordered-tokens (order-tokens token-in token-out))
    (token-x (get token-a ordered-tokens))
    (token-y (get token-b ordered-tokens))
    (is-forward-swap (is-eq token-in token-x))
    (pool-data (get-pool-info token-x token-y))
    (reserve-in (if is-forward-swap (get reserve-a pool-data) (get reserve-b pool-data)))
    (reserve-out (if is-forward-swap (get reserve-b pool-data) (get reserve-a pool-data)))
    (fee-amount (/ (* amount-in (var-get swap-fee)) FEE-DENOMINATOR))
    (amount-in-after-fee (- amount-in fee-amount))
    (numerator (* amount-in-after-fee reserve-out))
    (denominator (+ reserve-in amount-in-after-fee))
    (amount-out (/ numerator denominator))
  )
    {
      amount-out: amount-out,
      fee-amount: fee-amount,
      price-impact: (/ (* amount-out PRECISION) reserve-out)
    }
  )
)

;; Get swap quote without executing
(define-read-only (get-swap-quote (token-in (string-ascii 10)) (token-out (string-ascii 10)) (amount-in uint))
  (calculate-swap-amount token-in token-out amount-in)
)

;; ==============================================
;; UTILITY FUNCTIONS
;; ==============================================

;; Helper function to get minimum of two uints
(define-private (min (a uint) (b uint))
  (if (<= a b) a b)
)

;; Order tokens consistently for pool mapping
(define-private (order-tokens (token-a (string-ascii 10)) (token-b (string-ascii 10)))
  (if (< (len token-a) (len token-b))
    { token-a: token-a, token-b: token-b }
    (if (> (len token-a) (len token-b))
      { token-a: token-b, token-b: token-a }
      (if (< (unwrap-panic (as-max-len? token-a u10)) (unwrap-panic (as-max-len? token-b u10)))
        { token-a: token-a, token-b: token-b }
        { token-a: token-b, token-b: token-a }
      )
    )
  )
)

;; ==============================================
;; READ-ONLY FUNCTIONS
;; ==============================================

;; Get pool information
(define-read-only (get-pool-info (token-a (string-ascii 10)) (token-b (string-ascii 10)))
  (match (map-get? pools { token-a: token-a, token-b: token-b })
    pool-data pool-data
    {
      reserve-a: u0,
      reserve-b: u0,
      total-lp-tokens: u0,
      fee-reserve-a: u0,
      fee-reserve-b: u0
    }
  )
)

;; Get LP token balance
(define-read-only (get-lp-balance (user principal) (token-a (string-ascii 10)) (token-b (string-ascii 10)))
  (match (map-get? lp-balances { user: user, token-a: token-a, token-b: token-b })
    balance-data (get balance balance-data)
    u0
  )
)

;; Get token information
(define-read-only (get-token-info (token (string-ascii 10)))
  (map-get? token-info { token: token })
)

;; Get swap history
(define-read-only (get-swap-info (user principal) (swap-id uint))
  (map-get? swap-history { user: user, swap-id: swap-id })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-pools: (var-get total-pools),
    swap-fee: (var-get swap-fee),
    protocol-fee-share: (var-get protocol-fee-share),
    contract-paused: (var-get contract-paused),
    next-swap-id: (var-get next-swap-id)
  }
)

;; ==============================================
;; ADMIN FUNCTIONS
;; ==============================================

;; Set swap fee (owner only)
(define-public (set-swap-fee (new-fee uint))
  (begin
    (asserts! (is-owner) ERR-UNAUTHORIZED)
    (asserts! (<= new-fee MAX-SWAP-FEE) ERR-INVALID-FEE)
    (ok (var-set swap-fee new-fee))
  )
)

;; Pause/unpause contract (owner only)
(define-public (set-contract-paused (paused bool))
  (begin
    (asserts! (is-owner) ERR-UNAUTHORIZED)
    (ok (var-set contract-paused paused))
  )
)

;; Update protocol fee share (owner only)
(define-public (set-protocol-fee-share (new-share uint))
  (begin
    (asserts! (is-owner) ERR-UNAUTHORIZED)
    (asserts! (<= new-share FEE-DENOMINATOR) ERR-INVALID-FEE)
    (ok (var-set protocol-fee-share new-share))
  )
)

;; Update oracle price (owner only)
(define-public (update-oracle-price (token (string-ascii 10)) (price uint))
  (begin
    (asserts! (is-owner) ERR-UNAUTHORIZED)
    (asserts! (is-valid-token token) ERR-INVALID-TOKEN)
    (ok (map-set oracle-prices
      { token: token }
      { price: price, last-update: stacks-block-height }
    ))
  )
)

;; Initialize the contract with default tokens
(define-private (init)
  (begin
    ;; Initialize supported stablecoins
    (unwrap! (initialize-token "USDC" "USD Coin" u6) ERR-UNAUTHORIZED)
    (unwrap! (initialize-token "USDT" "Tether" u6) ERR-UNAUTHORIZED)
    (unwrap! (initialize-token "DAI" "Dai Stablecoin" u18) ERR-UNAUTHORIZED)
    (unwrap! (initialize-token "BUSD" "Binance USD" u18) ERR-UNAUTHORIZED)
    
    ;; Set initial oracle prices (1:1 for stablecoins)
    (unwrap! (update-oracle-price "USDC" PRECISION) ERR-UNAUTHORIZED)
    (unwrap! (update-oracle-price "USDT" PRECISION) ERR-UNAUTHORIZED)
    (unwrap! (update-oracle-price "DAI" PRECISION) ERR-UNAUTHORIZED)
    (unwrap! (update-oracle-price "BUSD" PRECISION) ERR-UNAUTHORIZED)
    
    (ok true)
  )
)

;; Initialize contract on deployment
(init)

;; title: stablex-core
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

