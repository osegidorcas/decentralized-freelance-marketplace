;; Reputation System Smart Contract
;; Track and manage freelancer and client reputation scores

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u400))
(define-constant err-not-found (err u401))
(define-constant err-already-exists (err u402))
(define-constant err-invalid-parameters (err u403))
(define-constant err-unauthorized (err u404))
(define-constant max-rating u1000)
(define-constant min-rating u0)

;; data structures
(define-map user-profiles principal {
    username: (string-ascii 50),
    user-type: (string-ascii 20), ;; "freelancer", "client", "both"
    overall-rating: uint, ;; 0-1000
    total-reviews: uint,
    skills: (list 20 (string-ascii 30)),
    portfolio-hash: (optional (string-ascii 64)),
    bio: (string-ascii 300),
    location: (string-ascii 50),
    joined-at: uint,
    is-verified: bool,
    total-earned: uint,
    completion-rate: uint ;; 0-100 percentage
})

(define-map skill-endorsements {skill: (string-ascii 30), user: principal} {
    endorser: principal,
    endorsement-count: uint,
    last-endorsed: uint,
    skill-level: uint ;; 1-10 expertise level
})

(define-map project-reviews uint {
    project-id: uint,
    reviewer: principal,
    reviewee: principal,
    rating: uint, ;; 0-1000
    review-text: (string-ascii 500),
    skills-demonstrated: (list 10 (string-ascii 30)),
    communication-rating: uint,
    quality-rating: uint,
    timeliness-rating: uint,
    created-at: uint,
    is-verified: bool
})

(define-map skill-verifications {user: principal, skill: (string-ascii 30)} {
    verifier: principal,
    verification-type: (string-ascii 20), ;; "test", "project", "endorsement"
    score: uint, ;; 0-100
    certificate-hash: (optional (string-ascii 64)),
    verified-at: uint,
    expires-at: (optional uint)
})

;; data vars
(define-data-var next-review-id uint u1)
(define-data-var total-users uint u0)
(define-data-var total-reviews uint u0)
(define-data-var contract-active bool true)

;; private functions
(define-private (calculate-weighted-rating (current-rating uint) (new-rating uint) (total-reviews uint))
    (if (is-eq total-reviews u0)
        new-rating
        (/ (+ (* current-rating total-reviews) new-rating) (+ total-reviews u1))))

(define-private (is-valid-rating (rating uint))
    (and (<= rating max-rating) (>= rating min-rating)))

(define-private (update-skill-level (user principal) (skill (string-ascii 30)) (performance-score uint))
    (let ((current-endorsement (map-get? skill-endorsements {skill: skill, user: user})))
        (match current-endorsement
            endorsement-data (map-set skill-endorsements {skill: skill, user: user} (merge endorsement-data {
                skill-level: (min (+ (get skill-level endorsement-data) (/ performance-score u100)) u10)
            }))
            (map-set skill-endorsements {skill: skill, user: user} {
                endorser: tx-sender,
                endorsement-count: u1,
                last-endorsed: stacks-block-height,
                skill-level: (min (/ performance-score u100) u10)
            }))))

;; public functions
(define-public (create-profile (username (string-ascii 50)) (user-type (string-ascii 20))
                              (skills (list 20 (string-ascii 30))) (bio (string-ascii 300))
                              (location (string-ascii 50)))
    (begin
        (asserts! (var-get contract-active) err-unauthorized)
        (asserts! (is-none (map-get? user-profiles tx-sender)) err-already-exists)
        (asserts! (or (is-eq user-type "freelancer") (is-eq user-type "client") (is-eq user-type "both")) err-invalid-parameters)
        
        (map-set user-profiles tx-sender {
            username: username,
            user-type: user-type,
            overall-rating: u500, ;; Start with neutral rating
            total-reviews: u0,
            skills: skills,
            portfolio-hash: none,
            bio: bio,
            location: location,
            joined-at: stacks-block-height,
            is-verified: false,
            total-earned: u0,
            completion-rate: u0
        })
        
        (var-set total-users (+ (var-get total-users) u1))
        (ok true)))

(define-public (submit-review (project-id uint) (reviewee principal) (rating uint)
                             (review-text (string-ascii 500)) (skills-demonstrated (list 10 (string-ascii 30)))
                             (communication-rating uint) (quality-rating uint) (timeliness-rating uint))
    (let ((review-id (var-get next-review-id))
          (reviewee-profile (unwrap! (map-get? user-profiles reviewee) err-not-found)))
        
        (asserts! (var-get contract-active) err-unauthorized)
        (asserts! (not (is-eq tx-sender reviewee)) err-invalid-parameters)
        (asserts! (is-valid-rating rating) err-invalid-parameters)
        (asserts! (is-valid-rating communication-rating) err-invalid-parameters)
        (asserts! (is-valid-rating quality-rating) err-invalid-parameters)
        (asserts! (is-valid-rating timeliness-rating) err-invalid-parameters)
        
        ;; Create review record
        (map-set project-reviews review-id {
            project-id: project-id,
            reviewer: tx-sender,
            reviewee: reviewee,
            rating: rating,
            review-text: review-text,
            skills-demonstrated: skills-demonstrated,
            communication-rating: communication-rating,
            quality-rating: quality-rating,
            timeliness-rating: timeliness-rating,
            created-at: stacks-block-height,
            is-verified: false
        })
        
        ;; Update reviewee's profile with new rating
        (let ((new-overall-rating (calculate-weighted-rating (get overall-rating reviewee-profile) 
                                                            rating (get total-reviews reviewee-profile))))
            (map-set user-profiles reviewee (merge reviewee-profile {
                overall-rating: new-overall-rating,
                total-reviews: (+ (get total-reviews reviewee-profile) u1)
            })))
        
        ;; Update skill levels based on demonstrated skills
        (map update-skill-level (list reviewee reviewee reviewee reviewee reviewee) 
             skills-demonstrated 
             (list rating rating rating rating rating))
        
        (var-set next-review-id (+ review-id u1))
        (var-set total-reviews (+ (var-get total-reviews) u1))
        
        (ok review-id)))

(define-public (endorse-skill (user principal) (skill (string-ascii 30)) (skill-level uint))
    (begin
        (asserts! (var-get contract-active) err-unauthorized)
        (asserts! (is-some (map-get? user-profiles user)) err-not-found)
        (asserts! (not (is-eq tx-sender user)) err-invalid-parameters)
        (asserts! (and (>= skill-level u1) (<= skill-level u10)) err-invalid-parameters)
        
        (let ((current-endorsement (map-get? skill-endorsements {skill: skill, user: user})))
            (match current-endorsement
                endorsement-data (map-set skill-endorsements {skill: skill, user: user} (merge endorsement-data {
                    endorsement-count: (+ (get endorsement-count endorsement-data) u1),
                    last-endorsed: stacks-block-height,
                    skill-level: (/ (+ (* (get skill-level endorsement-data) (get endorsement-count endorsement-data)) skill-level)
                                   (+ (get endorsement-count endorsement-data) u1))
                }))
                (map-set skill-endorsements {skill: skill, user: user} {
                    endorser: tx-sender,
                    endorsement-count: u1,
                    last-endorsed: stacks-block-height,
                    skill-level: skill-level
                })))
        
        (ok true)))

(define-public (verify-skill (user principal) (skill (string-ascii 30)) (verification-type (string-ascii 20))
                            (score uint) (certificate-hash (optional (string-ascii 64))) (expires-at (optional uint)))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (var-get contract-active) err-unauthorized)
        (asserts! (is-some (map-get? user-profiles user)) err-not-found)
        (asserts! (<= score u100) err-invalid-parameters)
        
        (map-set skill-verifications {user: user, skill: skill} {
            verifier: tx-sender,
            verification-type: verification-type,
            score: score,
            certificate-hash: certificate-hash,
            verified-at: stacks-block-height,
            expires-at: expires-at
        })
        
        (ok true)))

(define-public (update-completion-rate (user principal) (new-rate uint))
    (let ((user-profile (unwrap! (map-get? user-profiles user) err-not-found)))
        (asserts! (or (is-eq tx-sender user) (is-eq tx-sender contract-owner)) err-unauthorized)
        (asserts! (<= new-rate u100) err-invalid-parameters)
        
        (map-set user-profiles user (merge user-profile {
            completion-rate: new-rate
        }))
        
        (ok true)))

;; read-only functions
(define-read-only (get-user-profile (user principal))
    (map-get? user-profiles user))

(define-read-only (get-review-details (review-id uint))
    (map-get? project-reviews review-id))

(define-read-only (get-skill-endorsement (skill (string-ascii 30)) (user principal))
    (map-get? skill-endorsements {skill: skill, user: user}))

(define-read-only (get-skill-verification (user principal) (skill (string-ascii 30)))
    (map-get? skill-verifications {user: user, skill: skill}))

(define-read-only (get-contract-stats)
    {
        total-users: (var-get total-users),
        total-reviews: (var-get total-reviews),
        next-review-id: (var-get next-review-id),
        contract-active: (var-get contract-active)
    })

