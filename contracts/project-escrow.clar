;; Project Escrow Smart Contract
;; Hold funds in escrow until project milestones are completed

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-not-found (err u301))
(define-constant err-already-exists (err u302))
(define-constant err-invalid-parameters (err u303))
(define-constant err-unauthorized (err u304))
(define-constant err-insufficient-funds (err u305))
(define-constant err-project-completed (err u306))
(define-constant err-milestone-not-ready (err u307))
(define-constant max-milestones u20)
(define-constant dispute-timeout-blocks u1008) ;; ~7 days

;; data structures
(define-map projects uint {
    client: principal,
    freelancer: principal,
    total-amount: uint,
    escrow-amount: uint,
    project-title: (string-ascii 100),
    project-description: (string-ascii 500),
    status: (string-ascii 20), ;; "active", "completed", "cancelled", "disputed"
    created-at: uint,
    deadline: uint,
    completed-at: (optional uint)
})

(define-map project-milestones uint {
    project-id: uint,
    milestone-number: uint,
    description: (string-ascii 300),
    amount: uint,
    status: (string-ascii 15), ;; "pending", "submitted", "approved", "paid"
    deliverable-hash: (optional (string-ascii 64)),
    due-date: uint,
    submitted-at: (optional uint),
    approved-at: (optional uint)
})

(define-map user-stats principal {
    total-projects: uint,
    completed-projects: uint,
    total-earned: uint,
    total-spent: uint,
    active-projects: uint,
    reputation-score: uint
})

;; data vars
(define-data-var next-project-id uint u1)
(define-data-var next-milestone-id uint u1)
(define-data-var total-projects uint u0)
(define-data-var total-escrowed uint u0)
(define-data-var contract-paused bool false)

;; private functions
(define-private (update-user-stats (user principal) (amount uint) (completed bool) (is-earning bool))
    (let ((current-stats (default-to 
                          {total-projects: u0, completed-projects: u0, total-earned: u0, 
                           total-spent: u0, active-projects: u0, reputation-score: u500}
                          (map-get? user-stats user))))
        (map-set user-stats user (merge current-stats {
            total-projects: (+ (get total-projects current-stats) u1),
            completed-projects: (if completed (+ (get completed-projects current-stats) u1) (get completed-projects current-stats)),
            total-earned: (if is-earning (+ (get total-earned current-stats) amount) (get total-earned current-stats)),
            total-spent: (if is-earning (get total-spent current-stats) (+ (get total-spent current-stats) amount)),
            reputation-score: (if completed 
                               (min (+ (get reputation-score current-stats) u25) u1000)
                               (get reputation-score current-stats))
        }))))

;; public functions
(define-public (create-project (freelancer principal) (total-amount uint) (escrow-amount uint)
                              (title (string-ascii 100)) (description (string-ascii 500)) (deadline uint))
    (let ((project-id (var-get next-project-id)))
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (> total-amount u0) err-invalid-parameters)
        (asserts! (>= escrow-amount total-amount) err-invalid-parameters)
        (asserts! (> deadline stacks-block-height) err-invalid-parameters)
        
        ;; Transfer escrow funds to contract
        (try! (stx-transfer? escrow-amount tx-sender (as-contract tx-sender)))
        
        ;; Create project record
        (map-set projects project-id {
            client: tx-sender,
            freelancer: freelancer,
            total-amount: total-amount,
            escrow-amount: escrow-amount,
            project-title: title,
            project-description: description,
            status: "active",
            created-at: stacks-block-height,
            deadline: deadline,
            completed-at: none
        })
        
        ;; Update stats
        (var-set next-project-id (+ project-id u1))
        (var-set total-projects (+ (var-get total-projects) u1))
        (var-set total-escrowed (+ (var-get total-escrowed) escrow-amount))
        
        (try! (update-user-stats tx-sender total-amount false false))
        (try! (update-user-stats freelancer total-amount false true))
        
        (ok project-id)))

(define-public (create-milestone (project-id uint) (description (string-ascii 300)) (amount uint) (due-date uint))
    (let ((project-data (unwrap! (map-get? projects project-id) err-not-found))
          (milestone-id (var-get next-milestone-id)))
        
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (is-eq tx-sender (get client project-data)) err-unauthorized)
        (asserts! (is-eq (get status project-data) "active") err-project-completed)
        (asserts! (> amount u0) err-invalid-parameters)
        (asserts! (> due-date stacks-block-height) err-invalid-parameters)
        
        (map-set project-milestones milestone-id {
            project-id: project-id,
            milestone-number: milestone-id,
            description: description,
            amount: amount,
            status: "pending",
            deliverable-hash: none,
            due-date: due-date,
            submitted-at: none,
            approved-at: none
        })
        
        (var-set next-milestone-id (+ milestone-id u1))
        (ok milestone-id)))

(define-public (approve-milestone (milestone-id uint))
    (let ((milestone-data (unwrap! (map-get? project-milestones milestone-id) err-not-found))
          (project-data (unwrap! (map-get? projects (get project-id milestone-data)) err-not-found)))
        
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (is-eq tx-sender (get client project-data)) err-unauthorized)
        
        ;; Release payment to freelancer
        (try! (as-contract (stx-transfer? (get amount milestone-data) tx-sender (get freelancer project-data))))
        
        ;; Update milestone status
        (map-set project-milestones milestone-id (merge milestone-data {
            status: "paid",
            approved-at: (some stacks-block-height)
        }))
        
        (var-set total-escrowed (- (var-get total-escrowed) (get amount milestone-data)))
        (ok true)))

;; read-only functions
(define-read-only (get-project-details (project-id uint))
    (map-get? projects project-id))

(define-read-only (get-milestone-details (milestone-id uint))
    (map-get? project-milestones milestone-id))

(define-read-only (get-user-stats (user principal))
    (map-get? user-stats user))

(define-read-only (get-contract-stats)
    {
        total-projects: (var-get total-projects),
        total-escrowed: (var-get total-escrowed),
        next-project-id: (var-get next-project-id),
        contract-paused: (var-get contract-paused)
    })

