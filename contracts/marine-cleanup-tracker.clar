;; Marine Cleanup Tracker Smart Contract
;; Records and verifies ocean cleanup activities including plastic waste removal,
;; marine debris collection coordinates, and ecosystem restoration progress

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-OWNER-ONLY (err u100))
(define-constant ERR-NOT-FOUND (err u101))
(define-constant ERR-ALREADY-EXISTS (err u102))
(define-constant ERR-INVALID-PARAMS (err u103))
(define-constant ERR-UNAUTHORIZED (err u104))
(define-constant ERR-INACTIVE-OPERATION (err u105))

;; Data Variables
(define-data-var next-cleanup-id uint u1)
(define-data-var next-organization-id uint u1)
(define-data-var total-plastic-removed uint u0)
(define-data-var total-operations uint u0)

;; Data Maps
(define-map cleanup-operations
  { cleanup-id: uint }
  {
    organization-id: uint,
    latitude: int,
    longitude: int,
    plastic-removed-kg: uint,
    debris-removed-kg: uint,
    area-cleaned-sqm: uint,
    timestamp: uint,
    verified: bool,
    verifier: (optional principal),
    operation-status: (string-ascii 20)
  }
)

(define-map organizations
  { org-id: uint }
  {
    name: (string-ascii 100),
    owner: principal,
    verified: bool,
    total-cleanups: uint,
    total-plastic-removed: uint,
    registration-timestamp: uint,
    status: (string-ascii 20)
  }
)

(define-map organization-principals
  { owner: principal }
  { org-id: uint }
)

(define-map cleanup-sensors
  { cleanup-id: uint, sensor-id: (string-ascii 50) }
  {
    sensor-type: (string-ascii 30),
    reading-value: uint,
    reading-unit: (string-ascii 10),
    timestamp: uint,
    verified: bool
  }
)

(define-map geographic-zones
  { zone-id: (string-ascii 50) }
  {
    name: (string-ascii 100),
    min-latitude: int,
    max-latitude: int,
    min-longitude: int,
    max-longitude: int,
    priority-level: uint,
    total-cleanups: uint
  }
)

;; Public Functions

;; Register a new cleanup organization
(define-public (register-organization (name (string-ascii 100)))
  (let 
    (
      (new-org-id (var-get next-organization-id))
      (caller tx-sender)
    )
    (asserts! (is-none (map-get? organization-principals {owner: caller})) ERR-ALREADY-EXISTS)
    (asserts! (> (len name) u0) ERR-INVALID-PARAMS)
    
    (map-set organizations
      {org-id: new-org-id}
      {
        name: name,
        owner: caller,
        verified: false,
        total-cleanups: u0,
        total-plastic-removed: u0,
        registration-timestamp: burn-block-height,
        status: "active"
      }
    )
    
    (map-set organization-principals
      {owner: caller}
      {org-id: new-org-id}
    )
    
    (var-set next-organization-id (+ new-org-id u1))
    (ok new-org-id)
  )
)

;; Verify an organization (owner only)
(define-public (verify-organization (org-id uint))
  (let
    (
      (organization (unwrap! (map-get? organizations {org-id: org-id}) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    
    (map-set organizations
      {org-id: org-id}
      (merge organization {verified: true})
    )
    (ok true)
  )
)

;; Record a new cleanup operation
(define-public (record-cleanup-operation
    (latitude int)
    (longitude int) 
    (plastic-removed-kg uint)
    (debris-removed-kg uint)
    (area-cleaned-sqm uint)
  )
  (let
    (
      (caller tx-sender)
      (org-data (unwrap! (map-get? organization-principals {owner: caller}) ERR-UNAUTHORIZED))
      (org-id (get org-id org-data))
      (organization (unwrap! (map-get? organizations {org-id: org-id}) ERR-NOT-FOUND))
      (new-cleanup-id (var-get next-cleanup-id))
    )
    (asserts! (is-eq (get status organization) "active") ERR-INACTIVE-OPERATION)
    (asserts! (and (> plastic-removed-kg u0) (> area-cleaned-sqm u0)) ERR-INVALID-PARAMS)
    
    ;; Record the cleanup operation
    (map-set cleanup-operations
      {cleanup-id: new-cleanup-id}
      {
        organization-id: org-id,
        latitude: latitude,
        longitude: longitude,
        plastic-removed-kg: plastic-removed-kg,
        debris-removed-kg: debris-removed-kg,
        area-cleaned-sqm: area-cleaned-sqm,
        timestamp: burn-block-height,
        verified: false,
        verifier: none,
        operation-status: "pending"
      }
    )
    
    ;; Update organization stats
    (map-set organizations
      {org-id: org-id}
      (merge organization 
        {
          total-cleanups: (+ (get total-cleanups organization) u1),
          total-plastic-removed: (+ (get total-plastic-removed organization) plastic-removed-kg)
        }
      )
    )
    
    ;; Update global stats
    (var-set next-cleanup-id (+ new-cleanup-id u1))
    (var-set total-plastic-removed (+ (var-get total-plastic-removed) plastic-removed-kg))
    (var-set total-operations (+ (var-get total-operations) u1))
    
    (ok new-cleanup-id)
  )
)

;; Verify a cleanup operation
(define-public (verify-cleanup-operation (cleanup-id uint))
  (let
    (
      (cleanup (unwrap! (map-get? cleanup-operations {cleanup-id: cleanup-id}) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (asserts! (not (get verified cleanup)) ERR-INVALID-PARAMS)
    
    (map-set cleanup-operations
      {cleanup-id: cleanup-id}
      (merge cleanup 
        {
          verified: true,
          verifier: (some tx-sender),
          operation-status: "verified"
        }
      )
    )
    (ok true)
  )
)

;; Add sensor data to a cleanup operation
(define-public (add-sensor-data
    (cleanup-id uint)
    (sensor-id (string-ascii 50))
    (sensor-type (string-ascii 30))
    (reading-value uint)
    (reading-unit (string-ascii 10))
  )
  (let
    (
      (cleanup (unwrap! (map-get? cleanup-operations {cleanup-id: cleanup-id}) ERR-NOT-FOUND))
      (caller tx-sender)
      (org-data (unwrap! (map-get? organization-principals {owner: caller}) ERR-UNAUTHORIZED))
      (org-id (get org-id org-data))
    )
    (asserts! (is-eq (get organization-id cleanup) org-id) ERR-UNAUTHORIZED)
    (asserts! (> (len sensor-id) u0) ERR-INVALID-PARAMS)
    
    (map-set cleanup-sensors
      {cleanup-id: cleanup-id, sensor-id: sensor-id}
      {
        sensor-type: sensor-type,
        reading-value: reading-value,
        reading-unit: reading-unit,
        timestamp: burn-block-height,
        verified: false
      }
    )
    (ok true)
  )
)

;; Define a geographic cleanup zone
(define-public (define-geographic-zone
    (zone-id (string-ascii 50))
    (name (string-ascii 100))
    (min-lat int)
    (max-lat int)
    (min-lon int)
    (max-lon int)
    (priority uint)
  )
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (asserts! (is-none (map-get? geographic-zones {zone-id: zone-id})) ERR-ALREADY-EXISTS)
    (asserts! (and (< min-lat max-lat) (< min-lon max-lon)) ERR-INVALID-PARAMS)
    
    (map-set geographic-zones
      {zone-id: zone-id}
      {
        name: name,
        min-latitude: min-lat,
        max-latitude: max-lat,
        min-longitude: min-lon,
        max-longitude: max-lon,
        priority-level: priority,
        total-cleanups: u0
      }
    )
    (ok true)
  )
)

;; Read-only Functions

;; Get cleanup operation details
(define-read-only (get-cleanup-operation (cleanup-id uint))
  (map-get? cleanup-operations {cleanup-id: cleanup-id})
)

;; Get organization details
(define-read-only (get-organization (org-id uint))
  (map-get? organizations {org-id: org-id})
)

;; Get organization by principal
(define-read-only (get-organization-by-principal (owner principal))
  (match (map-get? organization-principals {owner: owner})
    org-data (map-get? organizations {org-id: (get org-id org-data)})
    none
  )
)

;; Get sensor data
(define-read-only (get-sensor-data (cleanup-id uint) (sensor-id (string-ascii 50)))
  (map-get? cleanup-sensors {cleanup-id: cleanup-id, sensor-id: sensor-id})
)

;; Get geographic zone
(define-read-only (get-geographic-zone (zone-id (string-ascii 50)))
  (map-get? geographic-zones {zone-id: zone-id})
)

;; Get global statistics
(define-read-only (get-global-stats)
  {
    total-plastic-removed: (var-get total-plastic-removed),
    total-operations: (var-get total-operations),
    next-cleanup-id: (var-get next-cleanup-id),
    next-organization-id: (var-get next-organization-id)
  }
)

;; Check if organization is verified
(define-read-only (is-organization-verified (org-id uint))
  (match (map-get? organizations {org-id: org-id})
    org (get verified org)
    false
  )
)

;; Check if cleanup is verified
(define-read-only (is-cleanup-verified (cleanup-id uint))
  (match (map-get? cleanup-operations {cleanup-id: cleanup-id})
    cleanup (get verified cleanup)
    false
  )
)
