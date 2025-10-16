;; Ferticoin Token Manager Contract
;; Manages fertilizer credit tokens (FCOIN) for farmers and suppliers

;; Constants and Error Codes
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INSUFFICIENT_BALANCE (err u101))
(define-constant ERR_INVALID_AMOUNT (err u102))
(define-constant ERR_TOKEN_NOT_FOUND (err u103))
(define-constant ERR_TRANSFER_FAILED (err u104))
(define-constant ERR_MINT_FAILED (err u105))
(define-constant ERR_BURN_FAILED (err u106))
(define-constant ERR_INVALID_RECIPIENT (err u107))
(define-constant ERR_CONTRACT_PAUSED (err u108))
(define-constant ERR_DAILY_LIMIT_EXCEEDED (err u109))
(define-constant ERR_BLACKLISTED_ADDRESS (err u110))

;; Token Configuration Constants
(define-constant TOKEN_NAME "Ferticoin")
(define-constant TOKEN_SYMBOL "FCOIN")
(define-constant TOKEN_DECIMALS u6)
(define-constant MAX_SUPPLY u1000000000000000) ;; 1 billion FCOIN with 6 decimals
(define-constant MAX_MINT_PER_TX u1000000000000) ;; 1 million FCOIN per transaction
(define-constant DAILY_MINT_LIMIT u5000000000000) ;; 5 million FCOIN per day
(define-constant MIN_TRANSFER_AMOUNT u1000000) ;; 1 FCOIN minimum transfer

;; Data Variables
(define-data-var total-supply uint u0)
(define-data-var contract-admin principal CONTRACT_OWNER)
(define-data-var contract-paused bool false)
(define-data-var daily-minted uint u0)
(define-data-var last-mint-day uint u0)
(define-data-var total-burned uint u0)
(define-data-var total-transfers uint u0)

;; Data Maps
;; Token balances for each address
(define-map token-balances
    principal
    uint
)

;; Transfer allowances (spender -> owner -> amount)
(define-map token-allowances
    { spender: principal, owner: principal }
    uint
)

;; Transaction history for auditing
(define-map transaction-history
    { tx-id: uint, sender: principal }
    {
        recipient: principal,
        amount: uint,
        tx-type: (string-ascii 20), ;; "mint", "burn", "transfer"
        timestamp: uint,
        block-height: uint,
        memo: (optional (string-utf8 100))
    }
)

(define-data-var next-tx-id uint u1)

;; Farmer registration and verification
(define-map registered-farmers
    principal
    {
        registration-date: uint,
        verified: bool,
        total-received: uint,
        total-spent: uint,
        last-activity: uint,
        farmer-id: (string-ascii 50),
        location: (string-ascii 100)
    }
)

;; Blacklisted addresses (for fraud prevention)
(define-map blacklisted-addresses
    principal
    {
        blacklisted-at: uint,
        reason: (string-utf8 200),
        blacklisted-by: principal
    }
)

;; Daily statistics for monitoring
(define-map daily-stats
    uint ;; day (block-height / 144)
    {
        tokens-minted: uint,
        tokens-burned: uint,
        tokens-transferred: uint,
        active-farmers: uint,
        total-transactions: uint
    }
)

;; Emergency controls
(define-map emergency-controls
    (string-ascii 20)
    {
        enabled: bool,
        set-by: principal,
        set-at: uint
    }
)

;; Public Functions

;; Issue new FCOIN tokens to a farmer (admin only)
(define-public (issue-tokens (recipient principal) (amount uint) (memo (optional (string-utf8 100))))
    (let (
        (current-day (/ stacks-block-height u144))
        (current-supply (var-get total-supply))
        (daily-minted-today (if (is-eq current-day (var-get last-mint-day))
            (var-get daily-minted)
            u0
        ))
        (tx-id (var-get next-tx-id))
    )
        ;; Security checks
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (is-eq tx-sender (var-get contract-admin)) ERR_UNAUTHORIZED)
        (asserts! (> amount u0) ERR_INVALID_AMOUNT)
        (asserts! (<= amount MAX_MINT_PER_TX) ERR_INVALID_AMOUNT)
        (asserts! (<= (+ current-supply amount) MAX_SUPPLY) ERR_MINT_FAILED)
        (asserts! (<= (+ daily-minted-today amount) DAILY_MINT_LIMIT) ERR_DAILY_LIMIT_EXCEEDED)
        (asserts! (is-none (map-get? blacklisted-addresses recipient)) ERR_BLACKLISTED_ADDRESS)
        
        ;; Update recipient balance
        (let ((current-balance (default-to u0 (map-get? token-balances recipient))))
            (map-set token-balances recipient (+ current-balance amount))
        )
        
        ;; Update contract state
        (var-set total-supply (+ current-supply amount))
        
        ;; Update daily tracking
        (if (not (is-eq current-day (var-get last-mint-day)))
            (begin
                (var-set last-mint-day current-day)
                (var-set daily-minted amount)
            )
            (var-set daily-minted (+ daily-minted-today amount))
        )
        
        ;; Record transaction
        (map-set transaction-history
            { tx-id: tx-id, sender: tx-sender }
            {
                recipient: recipient,
                amount: amount,
                tx-type: "mint",
                timestamp: stacks-block-height,
                block-height: stacks-block-height,
                memo: memo
            }
        )
        (var-set next-tx-id (+ tx-id u1))
        
        ;; Update farmer info if registered
        (match (map-get? registered-farmers recipient)
            farmer-info (map-set registered-farmers recipient (merge farmer-info {
                total-received: (+ (get total-received farmer-info) amount),
                last-activity: stacks-block-height
            }))
            true ;; Farmer not registered, that's okay for token issuance
        )
        
        ;; Update daily statistics
        (let ((stats (default-to {
            tokens-minted: u0,
            tokens-burned: u0,
            tokens-transferred: u0,
            active-farmers: u0,
            total-transactions: u0
        } (map-get? daily-stats current-day))))
            (map-set daily-stats current-day (merge stats {
                tokens-minted: (+ (get tokens-minted stats) amount),
                total-transactions: (+ (get total-transactions stats) u1)
            }))
        )
        
        (print {
            event: "tokens-issued",
            recipient: recipient,
            amount: amount,
            tx-id: tx-id,
            new-balance: (+ (default-to u0 (map-get? token-balances recipient)) amount)
        })
        
        (ok tx-id)
    )
)

;; Transfer tokens between users
(define-public (transfer (recipient principal) (amount uint) (memo (optional (string-utf8 100))))
    (let (
        (sender-balance (default-to u0 (map-get? token-balances tx-sender)))
        (recipient-balance (default-to u0 (map-get? token-balances recipient)))
        (tx-id (var-get next-tx-id))
    )
        ;; Security checks
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (> amount u0) ERR_INVALID_AMOUNT)
        (asserts! (>= amount MIN_TRANSFER_AMOUNT) ERR_INVALID_AMOUNT)
        (asserts! (>= sender-balance amount) ERR_INSUFFICIENT_BALANCE)
        (asserts! (not (is-eq tx-sender recipient)) ERR_INVALID_RECIPIENT)
        (asserts! (is-none (map-get? blacklisted-addresses tx-sender)) ERR_BLACKLISTED_ADDRESS)
        (asserts! (is-none (map-get? blacklisted-addresses recipient)) ERR_BLACKLISTED_ADDRESS)
        
        ;; Update balances
        (map-set token-balances tx-sender (- sender-balance amount))
        (map-set token-balances recipient (+ recipient-balance amount))
        
        ;; Update transfer counter
        (var-set total-transfers (+ (var-get total-transfers) u1))
        
        ;; Record transaction
        (map-set transaction-history
            { tx-id: tx-id, sender: tx-sender }
            {
                recipient: recipient,
                amount: amount,
                tx-type: "transfer",
                timestamp: stacks-block-height,
                block-height: stacks-block-height,
                memo: memo
            }
        )
        (var-set next-tx-id (+ tx-id u1))
        
        ;; Update farmer activity tracking
        (match (map-get? registered-farmers tx-sender)
            sender-info (map-set registered-farmers tx-sender (merge sender-info {
                last-activity: stacks-block-height
            }))
            true
        )
        
        (match (map-get? registered-farmers recipient)
            recipient-info (map-set registered-farmers recipient (merge recipient-info {
                last-activity: stacks-block-height
            }))
            true
        )
        
        ;; Update daily statistics
        (let ((current-day (/ stacks-block-height u144)))
            (let ((stats (default-to {
                tokens-minted: u0,
                tokens-burned: u0,
                tokens-transferred: u0,
                active-farmers: u0,
                total-transactions: u0
            } (map-get? daily-stats current-day))))
                (map-set daily-stats current-day (merge stats {
                    tokens-transferred: (+ (get tokens-transferred stats) amount),
                    total-transactions: (+ (get total-transactions stats) u1)
                }))
            )
        )
        
        (print {
            event: "tokens-transferred",
            sender: tx-sender,
            recipient: recipient,
            amount: amount,
            tx-id: tx-id
        })
        
        (ok tx-id)
    )
)

;; Burn tokens (used for redemption)
(define-public (burn-tokens (amount uint) (memo (optional (string-utf8 100))))
    (let (
        (sender-balance (default-to u0 (map-get? token-balances tx-sender)))
        (current-supply (var-get total-supply))
        (tx-id (var-get next-tx-id))
    )
        ;; Security checks
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (> amount u0) ERR_INVALID_AMOUNT)
        (asserts! (>= sender-balance amount) ERR_INSUFFICIENT_BALANCE)
        (asserts! (is-none (map-get? blacklisted-addresses tx-sender)) ERR_BLACKLISTED_ADDRESS)
        
        ;; Update balance and supply
        (map-set token-balances tx-sender (- sender-balance amount))
        (var-set total-supply (- current-supply amount))
        (var-set total-burned (+ (var-get total-burned) amount))
        
        ;; Record transaction
        (map-set transaction-history
            { tx-id: tx-id, sender: tx-sender }
            {
                recipient: tx-sender, ;; Burning to self
                amount: amount,
                tx-type: "burn",
                timestamp: stacks-block-height,
                block-height: stacks-block-height,
                memo: memo
            }
        )
        (var-set next-tx-id (+ tx-id u1))
        
        ;; Update farmer info
        (match (map-get? registered-farmers tx-sender)
            farmer-info (map-set registered-farmers tx-sender (merge farmer-info {
                total-spent: (+ (get total-spent farmer-info) amount),
                last-activity: stacks-block-height
            }))
            true
        )
        
        ;; Update daily statistics
        (let ((current-day (/ stacks-block-height u144)))
            (let ((stats (default-to {
                tokens-minted: u0,
                tokens-burned: u0,
                tokens-transferred: u0,
                active-farmers: u0,
                total-transactions: u0
            } (map-get? daily-stats current-day))))
                (map-set daily-stats current-day (merge stats {
                    tokens-burned: (+ (get tokens-burned stats) amount),
                    total-transactions: (+ (get total-transactions stats) u1)
                }))
            )
        )
        
        (print {
            event: "tokens-burned",
            burner: tx-sender,
            amount: amount,
            tx-id: tx-id,
            remaining-balance: (- sender-balance amount)
        })
        
        (ok tx-id)
    )
)

;; Register a farmer (can be called by farmer or admin)
(define-public (register-farmer (farmer principal) (farmer-id (string-ascii 50)) (location (string-ascii 100)))
    (let (
        (is-admin (is-eq tx-sender (var-get contract-admin)))
        (is-self-registration (is-eq tx-sender farmer))
    )
        ;; Only admin or the farmer themselves can register
        (asserts! (or is-admin is-self-registration) ERR_UNAUTHORIZED)
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (is-none (map-get? blacklisted-addresses farmer)) ERR_BLACKLISTED_ADDRESS)
        
        ;; Register farmer
        (map-set registered-farmers farmer {
            registration-date: stacks-block-height,
            verified: is-admin, ;; Only admin registration is automatically verified
            total-received: u0,
            total-spent: u0,
            last-activity: stacks-block-height,
            farmer-id: farmer-id,
            location: location
        })
        
        (print {
            event: "farmer-registered",
            farmer: farmer,
            farmer-id: farmer-id,
            location: location,
            verified: is-admin
        })
        
        (ok true)
    )
)

;; Verify a farmer (admin only)
(define-public (verify-farmer (farmer principal))
    (let (
        (farmer-info (unwrap! (map-get? registered-farmers farmer) ERR_TOKEN_NOT_FOUND))
    )
        (asserts! (is-eq tx-sender (var-get contract-admin)) ERR_UNAUTHORIZED)
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        
        (map-set registered-farmers farmer (merge farmer-info {
            verified: true
        }))
        
        (print {
            event: "farmer-verified",
            farmer: farmer
        })
        
        (ok true)
    )
)

;; Blacklist an address (admin only)
(define-public (blacklist-address (address principal) (reason (string-utf8 200)))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-admin)) ERR_UNAUTHORIZED)
        
        (map-set blacklisted-addresses address {
            blacklisted-at: stacks-block-height,
            reason: reason,
            blacklisted-by: tx-sender
        })
        
        (print {
            event: "address-blacklisted",
            address: address,
            reason: reason
        })
        
        (ok true)
    )
)

;; Remove address from blacklist (admin only)
(define-public (remove-from-blacklist (address principal))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-admin)) ERR_UNAUTHORIZED)
        
        (map-delete blacklisted-addresses address)
        
        (print {
            event: "address-removed-from-blacklist",
            address: address
        })
        
        (ok true)
    )
)

;; Read-only Functions

;; Get token balance
(define-read-only (get-balance (account principal))
    (default-to u0 (map-get? token-balances account))
)

;; Get token metadata
(define-read-only (get-token-info)
    {
        name: TOKEN_NAME,
        symbol: TOKEN_SYMBOL,
        decimals: TOKEN_DECIMALS,
        total-supply: (var-get total-supply),
        max-supply: MAX_SUPPLY,
        total-burned: (var-get total-burned),
        total-transfers: (var-get total-transfers)
    }
)

;; Get farmer information
(define-read-only (get-farmer-info (farmer principal))
    (map-get? registered-farmers farmer)
)

;; Get transaction history
(define-read-only (get-transaction (tx-id uint) (sender principal))
    (map-get? transaction-history { tx-id: tx-id, sender: sender })
)

;; Get daily statistics
(define-read-only (get-daily-stats (day uint))
    (map-get? daily-stats day)
)

;; Check if address is blacklisted
(define-read-only (is-blacklisted (address principal))
    (is-some (map-get? blacklisted-addresses address))
)

;; Get blacklist info
(define-read-only (get-blacklist-info (address principal))
    (map-get? blacklisted-addresses address)
)

;; Get current daily minting stats
(define-read-only (get-daily-mint-info)
    {
        current-day: (/ stacks-block-height u144),
        daily-limit: DAILY_MINT_LIMIT,
        daily-minted: (if (is-eq (/ stacks-block-height u144) (var-get last-mint-day))
            (var-get daily-minted)
            u0
        ),
        remaining-limit: (if (is-eq (/ stacks-block-height u144) (var-get last-mint-day))
            (- DAILY_MINT_LIMIT (var-get daily-minted))
            DAILY_MINT_LIMIT
        )
    }
)

;; Admin Functions

;; Update contract admin (current admin only)
(define-public (set-admin (new-admin principal))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-admin)) ERR_UNAUTHORIZED)
        (var-set contract-admin new-admin)
        (print {
            event: "admin-updated",
            old-admin: tx-sender,
            new-admin: new-admin
        })
        (ok true)
    )
)

;; Pause/unpause contract (admin only)
(define-public (set-contract-paused (paused bool))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-admin)) ERR_UNAUTHORIZED)
        (var-set contract-paused paused)
        (print {
            event: "contract-pause-status-changed",
            paused: paused
        })
        (ok true)
    )
)

;; title: token-manager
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

