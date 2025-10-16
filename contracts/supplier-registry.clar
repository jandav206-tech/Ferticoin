;; Ferticoin Supplier Registry Contract
;; Manages fertilizer suppliers, inventory, and redemption processes

;; Constants and Error Codes
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_SUPPLIER_NOT_FOUND (err u201))
(define-constant ERR_SUPPLIER_EXISTS (err u202))
(define-constant ERR_INSUFFICIENT_PAYMENT (err u203))
(define-constant ERR_INVALID_AMOUNT (err u204))
(define-constant ERR_SUPPLIER_NOT_APPROVED (err u205))
(define-constant ERR_SUPPLIER_SUSPENDED (err u206))
(define-constant ERR_INSUFFICIENT_INVENTORY (err u207))
(define-constant ERR_INVALID_PRODUCT (err u208))
(define-constant ERR_REDEMPTION_FAILED (err u209))
(define-constant ERR_CONTRACT_PAUSED (err u210))
(define-constant ERR_INVALID_COMMISSION (err u211))

;; Configuration Constants
(define-constant REGISTRATION_FEE u100000000) ;; 100 STX
(define-constant DEFAULT_COMMISSION_RATE u2) ;; 2% commission
(define-constant MAX_COMMISSION_RATE u10) ;; 10% maximum commission
(define-constant MIN_INVENTORY_VALUE u1000000) ;; 1 FCOIN minimum
(define-constant MAX_INVENTORY_VALUE u100000000000) ;; 100,000 FCOIN maximum
(define-constant REDEMPTION_TIMEOUT u4320) ;; 3 days in blocks

;; Data Variables
(define-data-var total-suppliers uint u0)
(define-data-var total-redemptions uint u0)
(define-data-var contract-admin principal CONTRACT_OWNER)
(define-data-var contract-paused bool false)
(define-data-var next-supplier-id uint u1)
(define-data-var next-redemption-id uint u1)
(define-data-var total-fees-collected uint u0)

;; Data Maps
;; Supplier registration and information
(define-map suppliers
    principal
    {
        supplier-id: uint,
        name: (string-utf8 100),
        description: (string-utf8 500),
        location: (string-ascii 100),
        contact-info: (string-ascii 200),
        registration-date: uint,
        status: (string-ascii 20), ;; "pending", "approved", "suspended", "rejected"
        commission-rate: uint,
        total-redemptions: uint,
        total-earnings: uint,
        rating: uint, ;; Out of 100
        last-activity: uint
    }
)

;; Supplier inventory tracking
(define-map supplier-inventory
    { supplier: principal, product-id: uint }
    {
        product-name: (string-utf8 100),
        product-type: (string-ascii 50), ;; "nitrogen", "phosphorus", "potassium", "mixed"
        price-per-unit: uint, ;; Price in FCOIN
        available-quantity: uint,
        unit-type: (string-ascii 20), ;; "kg", "lb", "bag", "ton"
        product-description: (string-utf8 300),
        last-updated: uint
    }
)

(define-data-var next-product-id uint u1)

;; Redemption tracking
(define-map redemptions
    uint ;; redemption-id
    {
        farmer: principal,
        supplier: principal,
        product-id: uint,
        quantity: uint,
        total-cost: uint, ;; Total cost in FCOIN
        commission: uint,
        status: (string-ascii 20), ;; "pending", "confirmed", "completed", "cancelled"
        created-at: uint,
        confirmed-at: (optional uint),
        completed-at: (optional uint),
        delivery-address: (string-utf8 200),
        notes: (optional (string-utf8 300))
    }
)

;; Supplier reviews and ratings
(define-map supplier-reviews
    { supplier: principal, farmer: principal, redemption-id: uint }
    {
        rating: uint, ;; 1-5 stars
        review-text: (string-utf8 500),
        created-at: uint
    }
)

;; Payment tracking for suppliers
(define-map supplier-payments
    { supplier: principal, payment-id: uint }
    {
        amount: uint,
        payment-type: (string-ascii 30), ;; "redemption", "bonus", "commission"
        redemption-id: (optional uint),
        paid-at: uint,
        paid-by: principal
    }
)

(define-data-var next-payment-id uint u1)

;; Regional supplier tracking
(define-map regional-suppliers
    (string-ascii 50) ;; region code
    (list 50 principal) ;; list of supplier addresses in region
)

;; Supplier application queue
(define-map supplier-applications
    principal
    {
        application-date: uint,
        business-license: (string-ascii 100),
        tax-id: (string-ascii 50),
        references: (list 3 (string-ascii 100)),
        status: (string-ascii 20),
        reviewed-by: (optional principal),
        reviewed-at: (optional uint)
    }
)

;; Public Functions

;; Apply to become a supplier
(define-public (apply-as-supplier (name (string-utf8 100)) (description (string-utf8 500)) (location (string-ascii 100)) (contact-info (string-ascii 200)) (business-license (string-ascii 100)) (tax-id (string-ascii 50)))
    (let (
        (registration-fee REGISTRATION_FEE)
    )
        ;; Security checks
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (is-none (map-get? suppliers tx-sender)) ERR_SUPPLIER_EXISTS)
        (asserts! (>= (stx-get-balance tx-sender) registration-fee) ERR_INSUFFICIENT_PAYMENT)
        
        ;; Transfer registration fee
        (try! (stx-transfer? registration-fee tx-sender (as-contract tx-sender)))
        
        ;; Create supplier application
        (map-set supplier-applications tx-sender {
            application-date: stacks-block-height,
            business-license: business-license,
            tax-id: tax-id,
            references: (list),
            status: "pending",
            reviewed-by: none,
            reviewed-at: none
        })
        
        ;; Create initial supplier record
        (let ((supplier-id (var-get next-supplier-id)))
            (map-set suppliers tx-sender {
                supplier-id: supplier-id,
                name: name,
                description: description,
                location: location,
                contact-info: contact-info,
                registration-date: stacks-block-height,
                status: "pending",
                commission-rate: DEFAULT_COMMISSION_RATE,
                total-redemptions: u0,
                total-earnings: u0,
                rating: u75, ;; Start with 75/100 rating
                last-activity: stacks-block-height
            })
            (var-set next-supplier-id (+ supplier-id u1))
        )
        
        ;; Update contract statistics
        (var-set total-suppliers (+ (var-get total-suppliers) u1))
        (var-set total-fees-collected (+ (var-get total-fees-collected) registration-fee))
        
        (print {
            event: "supplier-application-submitted",
            supplier: tx-sender,
            name: name,
            location: location,
            registration-fee: registration-fee
        })
        
        (ok true)
    )
)

;; Approve a supplier application (admin only)
(define-public (approve-supplier (supplier principal))
    (let (
        (supplier-info (unwrap! (map-get? suppliers supplier) ERR_SUPPLIER_NOT_FOUND))
        (application (unwrap! (map-get? supplier-applications supplier) ERR_SUPPLIER_NOT_FOUND))
    )
        (asserts! (is-eq tx-sender (var-get contract-admin)) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status supplier-info) "pending") ERR_UNAUTHORIZED)
        
        ;; Update supplier status
        (map-set suppliers supplier (merge supplier-info {
            status: "approved"
        }))
        
        ;; Update application status
        (map-set supplier-applications supplier (merge application {
            status: "approved",
            reviewed-by: (some tx-sender),
            reviewed-at: (some stacks-block-height)
        }))
        
        (print {
            event: "supplier-approved",
            supplier: supplier,
            approved-by: tx-sender
        })
        
        (ok true)
    )
)

;; Reject a supplier application (admin only)
(define-public (reject-supplier (supplier principal) (reason (string-utf8 200)))
    (let (
        (supplier-info (unwrap! (map-get? suppliers supplier) ERR_SUPPLIER_NOT_FOUND))
        (application (unwrap! (map-get? supplier-applications supplier) ERR_SUPPLIER_NOT_FOUND))
    )
        (asserts! (is-eq tx-sender (var-get contract-admin)) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status supplier-info) "pending") ERR_UNAUTHORIZED)
        
        ;; Update supplier status
        (map-set suppliers supplier (merge supplier-info {
            status: "rejected"
        }))
        
        ;; Update application status
        (map-set supplier-applications supplier (merge application {
            status: "rejected",
            reviewed-by: (some tx-sender),
            reviewed-at: (some stacks-block-height)
        }))
        
        ;; Refund registration fee (minus processing fee)
        (let ((refund-amount (/ (* REGISTRATION_FEE u90) u100))) ;; 90% refund
            (try! (as-contract (stx-transfer? refund-amount tx-sender supplier)))
        )
        
        (print {
            event: "supplier-rejected",
            supplier: supplier,
            reason: reason,
            rejected-by: tx-sender
        })
        
        (ok true)
    )
)

;; Add product to supplier inventory
(define-public (add-product (product-name (string-utf8 100)) (product-type (string-ascii 50)) (price-per-unit uint) (available-quantity uint) (unit-type (string-ascii 20)) (description (string-utf8 300)))
    (let (
        (supplier-info (unwrap! (map-get? suppliers tx-sender) ERR_SUPPLIER_NOT_FOUND))
        (product-id (var-get next-product-id))
    )
        ;; Security checks
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (is-eq (get status supplier-info) "approved") ERR_SUPPLIER_NOT_APPROVED)
        (asserts! (> price-per-unit u0) ERR_INVALID_AMOUNT)
        (asserts! (> available-quantity u0) ERR_INVALID_AMOUNT)
        (asserts! (>= price-per-unit MIN_INVENTORY_VALUE) ERR_INVALID_AMOUNT)
        
        ;; Add product to inventory
        (map-set supplier-inventory
            { supplier: tx-sender, product-id: product-id }
            {
                product-name: product-name,
                product-type: product-type,
                price-per-unit: price-per-unit,
                available-quantity: available-quantity,
                unit-type: unit-type,
                product-description: description,
                last-updated: stacks-block-height
            }
        )
        
        ;; Update supplier activity
        (map-set suppliers tx-sender (merge supplier-info {
            last-activity: stacks-block-height
        }))
        
        (var-set next-product-id (+ product-id u1))
        
        (print {
            event: "product-added",
            supplier: tx-sender,
            product-id: product-id,
            product-name: product-name,
            price-per-unit: price-per-unit,
            quantity: available-quantity
        })
        
        (ok product-id)
    )
)

;; Update product inventory
(define-public (update-product-inventory (product-id uint) (new-quantity uint) (new-price (optional uint)))
    (let (
        (supplier-info (unwrap! (map-get? suppliers tx-sender) ERR_SUPPLIER_NOT_FOUND))
        (product-info (unwrap! (map-get? supplier-inventory { supplier: tx-sender, product-id: product-id }) ERR_INVALID_PRODUCT))
    )
        ;; Security checks
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (is-eq (get status supplier-info) "approved") ERR_SUPPLIER_NOT_APPROVED)
        
        ;; Update product info
        (map-set supplier-inventory
            { supplier: tx-sender, product-id: product-id }
            (merge product-info {
                available-quantity: new-quantity,
                price-per-unit: (default-to (get price-per-unit product-info) new-price),
                last-updated: stacks-block-height
            })
        )
        
        ;; Update supplier activity
        (map-set suppliers tx-sender (merge supplier-info {
            last-activity: stacks-block-height
        }))
        
        (print {
            event: "product-inventory-updated",
            supplier: tx-sender,
            product-id: product-id,
            new-quantity: new-quantity,
            new-price: new-price
        })
        
        (ok true)
    )
)

;; Create a redemption request
(define-public (request-redemption (supplier principal) (product-id uint) (quantity uint) (delivery-address (string-utf8 200)))
    (let (
        (supplier-info (unwrap! (map-get? suppliers supplier) ERR_SUPPLIER_NOT_FOUND))
        (product-info (unwrap! (map-get? supplier-inventory { supplier: supplier, product-id: product-id }) ERR_INVALID_PRODUCT))
        (redemption-id (var-get next-redemption-id))
        (total-cost (* (get price-per-unit product-info) quantity))
        (commission-amount (/ (* total-cost (get commission-rate supplier-info)) u100))
    )
        ;; Security checks
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (is-eq (get status supplier-info) "approved") ERR_SUPPLIER_NOT_APPROVED)
        (asserts! (> quantity u0) ERR_INVALID_AMOUNT)
        (asserts! (<= quantity (get available-quantity product-info)) ERR_INSUFFICIENT_INVENTORY)
        
        ;; Create redemption record
        (map-set redemptions redemption-id {
            farmer: tx-sender,
            supplier: supplier,
            product-id: product-id,
            quantity: quantity,
            total-cost: total-cost,
            commission: commission-amount,
            status: "pending",
            created-at: stacks-block-height,
            confirmed-at: none,
            completed-at: none,
            delivery-address: delivery-address,
            notes: none
        })
        
        ;; Update counters
        (var-set next-redemption-id (+ redemption-id u1))
        (var-set total-redemptions (+ (var-get total-redemptions) u1))
        
        (print {
            event: "redemption-requested",
            redemption-id: redemption-id,
            farmer: tx-sender,
            supplier: supplier,
            product-id: product-id,
            quantity: quantity,
            total-cost: total-cost
        })
        
        (ok redemption-id)
    )
)

;; Confirm redemption (supplier only)
(define-public (confirm-redemption (redemption-id uint))
    (let (
        (redemption-info (unwrap! (map-get? redemptions redemption-id) ERR_REDEMPTION_FAILED))
        (supplier-info (unwrap! (map-get? suppliers tx-sender) ERR_SUPPLIER_NOT_FOUND))
    )
        ;; Security checks
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (is-eq tx-sender (get supplier redemption-info)) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status redemption-info) "pending") ERR_REDEMPTION_FAILED)
        (asserts! (is-eq (get status supplier-info) "approved") ERR_SUPPLIER_NOT_APPROVED)
        
        ;; Update redemption status
        (map-set redemptions redemption-id (merge redemption-info {
            status: "confirmed",
            confirmed-at: (some stacks-block-height)
        }))
        
        ;; Update supplier stats
        (map-set suppliers tx-sender (merge supplier-info {
            total-redemptions: (+ (get total-redemptions supplier-info) u1),
            last-activity: stacks-block-height
        }))
        
        ;; Reserve inventory
        (let ((product-info (unwrap! (map-get? supplier-inventory { supplier: tx-sender, product-id: (get product-id redemption-info) }) ERR_INVALID_PRODUCT)))
            (map-set supplier-inventory
                { supplier: tx-sender, product-id: (get product-id redemption-info) }
                (merge product-info {
                    available-quantity: (- (get available-quantity product-info) (get quantity redemption-info)),
                    last-updated: stacks-block-height
                })
            )
        )
        
        (print {
            event: "redemption-confirmed",
            redemption-id: redemption-id,
            supplier: tx-sender,
            farmer: (get farmer redemption-info)
        })
        
        (ok true)
    )
)

;; Complete redemption and process payment (supplier only)
(define-public (complete-redemption (redemption-id uint) (completion-notes (optional (string-utf8 300))))
    (let (
        (redemption-info (unwrap! (map-get? redemptions redemption-id) ERR_REDEMPTION_FAILED))
        (supplier-info (unwrap! (map-get? suppliers tx-sender) ERR_SUPPLIER_NOT_FOUND))
        (payment-id (var-get next-payment-id))
    )
        ;; Security checks
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (is-eq tx-sender (get supplier redemption-info)) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status redemption-info) "confirmed") ERR_REDEMPTION_FAILED)
        
        ;; Update redemption status
        (map-set redemptions redemption-id (merge redemption-info {
            status: "completed",
            completed-at: (some stacks-block-height),
            notes: completion-notes
        }))
        
        ;; Process payment to supplier
        (let ((payment-amount (- (get total-cost redemption-info) (get commission redemption-info))))
            ;; Record payment
            (map-set supplier-payments
                { supplier: tx-sender, payment-id: payment-id }
                {
                    amount: payment-amount,
                    payment-type: "redemption",
                    redemption-id: (some redemption-id),
                    paid-at: stacks-block-height,
                    paid-by: (var-get contract-admin)
                }
            )
            
            ;; Update supplier earnings
            (map-set suppliers tx-sender (merge supplier-info {
                total-earnings: (+ (get total-earnings supplier-info) payment-amount),
                last-activity: stacks-block-height
            }))
        )
        
        (var-set next-payment-id (+ payment-id u1))
        
        (print {
            event: "redemption-completed",
            redemption-id: redemption-id,
            supplier: tx-sender,
            farmer: (get farmer redemption-info),
            payment-amount: (- (get total-cost redemption-info) (get commission redemption-info))
        })
        
        (ok true)
    )
)

;; Submit supplier review (farmers only)
(define-public (submit-review (supplier principal) (redemption-id uint) (rating uint) (review-text (string-utf8 500)))
    (let (
        (redemption-info (unwrap! (map-get? redemptions redemption-id) ERR_REDEMPTION_FAILED))
    )
        ;; Security checks
        (asserts! (not (var-get contract-paused)) ERR_CONTRACT_PAUSED)
        (asserts! (is-eq tx-sender (get farmer redemption-info)) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status redemption-info) "completed") ERR_REDEMPTION_FAILED)
        (asserts! (and (>= rating u1) (<= rating u5)) ERR_INVALID_AMOUNT)
        
        ;; Submit review
        (map-set supplier-reviews
            { supplier: supplier, farmer: tx-sender, redemption-id: redemption-id }
            {
                rating: rating,
                review-text: review-text,
                created-at: stacks-block-height
            }
        )
        
        (print {
            event: "review-submitted",
            supplier: supplier,
            farmer: tx-sender,
            redemption-id: redemption-id,
            rating: rating
        })
        
        (ok true)
    )
)

;; Read-only Functions

;; Get supplier information
(define-read-only (get-supplier-info (supplier principal))
    (map-get? suppliers supplier)
)

;; Get supplier application
(define-read-only (get-supplier-application (supplier principal))
    (map-get? supplier-applications supplier)
)

;; Get product information
(define-read-only (get-product-info (supplier principal) (product-id uint))
    (map-get? supplier-inventory { supplier: supplier, product-id: product-id })
)

;; Get redemption information
(define-read-only (get-redemption-info (redemption-id uint))
    (map-get? redemptions redemption-id)
)

;; Get supplier review
(define-read-only (get-supplier-review (supplier principal) (farmer principal) (redemption-id uint))
    (map-get? supplier-reviews { supplier: supplier, farmer: farmer, redemption-id: redemption-id })
)

;; Get supplier payment
(define-read-only (get-supplier-payment (supplier principal) (payment-id uint))
    (map-get? supplier-payments { supplier: supplier, payment-id: payment-id })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
    {
        total-suppliers: (var-get total-suppliers),
        total-redemptions: (var-get total-redemptions),
        total-fees-collected: (var-get total-fees-collected),
        registration-fee: REGISTRATION_FEE,
        default-commission-rate: DEFAULT_COMMISSION_RATE,
        contract-paused: (var-get contract-paused)
    }
)

;; Admin Functions

;; Set contract admin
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

;; Pause/unpause contract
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

;; Suspend supplier
(define-public (suspend-supplier (supplier principal) (reason (string-utf8 200)))
    (let (
        (supplier-info (unwrap! (map-get? suppliers supplier) ERR_SUPPLIER_NOT_FOUND))
    )
        (asserts! (is-eq tx-sender (var-get contract-admin)) ERR_UNAUTHORIZED)
        
        (map-set suppliers supplier (merge supplier-info {
            status: "suspended"
        }))
        
        (print {
            event: "supplier-suspended",
            supplier: supplier,
            reason: reason,
            suspended-by: tx-sender
        })
        
        (ok true)
    )
)

;; title: supplier-registry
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

