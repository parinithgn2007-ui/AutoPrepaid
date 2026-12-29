# PS-5 Database Schema Design

**Status:** Design proposal for review. No SQL or migrations are included.

## 1. Design conventions

- PostgreSQL `uuid` primary keys use `gen_random_uuid()` as the default, except `profiles.id`, which equals the Supabase Auth user ID.
- Use `timestamptz` for instants, `date` for calendar dates, `numeric(12,2)` for INR amounts, and `text` with documented allowed values enforced by `CHECK` constraints or lookup tables in a later migration.
- Every mutable operational record should have `created_at timestamptz NOT NULL DEFAULT now()` and `updated_at timestamptz NOT NULL DEFAULT now()` unless it is explicitly an immutable event. Set `updated_at` using a trusted database trigger.
- Add `created_by uuid NULL REFERENCES profiles(id)` to records created by a user where attribution is useful. Server-generated actions must use the authenticated actor or an explicit service identity.
- IDs are opaque references, not authorization. RLS must enforce access. Store UTC instants; render in the relevant local timezone.
- Amounts are INR unless an explicit currency field says otherwise. Keep fare calculation inputs and outcomes as a durable snapshot.

## 2. Identity and access

### `profiles`

One application profile per Supabase Auth user.

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK, FK → `auth.users.id` `ON DELETE CASCADE` | no | Auth user ID |
| `display_name` | `text` | no | User-facing name |
| `phone` | `text` | yes | Normalized E.164 when available |
| `email` | `text` | yes | Display/contact copy; Auth remains authoritative |
| `avatar_path` | `text` | yes | Private/public storage reference per product policy; avoid public by default |
| `account_status` | `text` | no | `active` default; `pending`, `suspended`, `closed` |
| `created_at` | `timestamptz` | no | `now()` |
| `updated_at` | `timestamptz` | no | `now()` |

Unique: partial unique index on normalized `phone` when non-null if phone is an identity/contact uniqueness requirement; email uniqueness is managed by Auth. Provision on signup with a trusted trigger or server flow; users may update only safe profile fields.

### `user_roles`

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `user_id` | `uuid` FK → `profiles.id` `ON DELETE CASCADE` | no | Role holder |
| `role` | `text` | no | Canonical values: `admin`, `police`, `driver`, `passenger` |
| `granted_by` | `uuid` FK → `profiles.id` `ON DELETE SET NULL` | yes | Granting administrator/service actor |
| `granted_at` | `timestamptz` | no | `now()` |
| `revoked_at` | `timestamptz` | yes | Null means active |
| `revoked_by` | `uuid` FK → `profiles.id` `ON DELETE SET NULL` | yes | Revoking actor |

Constraints and indexes:

- `CHECK (role IN ('admin', 'police', 'driver', 'passenger'))` restricts values to the shared canonical role set.
- A partial unique index on `(user_id) WHERE revoked_at IS NULL` enforces **at most one active role per account** at the database level.
- A partial unique index on `(user_id, role) WHERE revoked_at IS NULL` is redundant if the preceding index exists, but may be retained only if it serves a documented query/index need. Do not use an unconditional `(user_id, role)` unique constraint: it would prevent granting the same role again after revocation.
- Add indexes on `(role) WHERE revoked_at IS NULL` and `(user_id, granted_at DESC)` for role checks and history.

The application and database role vocabulary is identical in React and Flutter: `admin`, `police`, `driver`, and `passenger`. Role assignment, replacement, and revocation must use a trusted transaction/function or Edge Function. Authenticated clients receive no direct `INSERT`, `UPDATE`, or `DELETE` permission on `user_roles`; RLS must not permit users to modify their own role rows. A role replacement atomically revokes the existing active row and inserts the new active row, recording actor and timestamps and appending an audit event. A user cannot grant, change, or revoke their own role. Never trust client-editable metadata or JWT claims as the current authoritative role source.

**First administrator bootstrap: pending design approval.** M1 creates no initial `admin` grant. The initial grant must use a one-time trusted operator-controlled process, not public signup, client code, user metadata, or a self-service endpoint. The exact operator identity verification, execution mechanism, and post-bootstrap lock-down procedure remain pending before any administrator is provisioned.

## 3. Driver and vehicle management

### `drivers`

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `user_id` | `uuid` FK → `profiles.id` | no | Driver account |
| `license_number` | `text` | no | Sensitive; store normalized value, restrict reads |
| `license_state` | `text` | yes | Issuing jurisdiction |
| `status` | `text` | no | `pending`, `active`, `suspended`, `rejected`, `inactive`; default `pending` |
| `verified_by` | `uuid` FK → `profiles.id` | yes | Verifying admin |
| `verified_at` | `timestamptz` | yes | Verification time |
| `notes` | `text` | yes | Restricted administrative notes |
| `created_at`, `updated_at` | `timestamptz` | no | `now()` |

Unique: `user_id`; unique normalized `license_number` (consider jurisdiction in key if licensing rules allow duplicates across states). Index `status`, `license_number` only for restricted operational lookups.

### `vehicles`

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `registration_number` | `text` | no | Normalized plate; sensitive operational identifier |
| `vehicle_type` | `text` | no | e.g. `auto_rickshaw`; keep extensible |
| `make_model` | `text` | yes | Vehicle details |
| `capacity` | `smallint` | yes | Positive passenger capacity |
| `status` | `text` | no | `pending`, `active`, `suspended`, `rejected`, `retired`; default `pending` |
| `verified_by` | `uuid` FK → `profiles.id` | yes | Administrative verifier |
| `verified_at` | `timestamptz` | yes | Verification time |
| `created_at`, `updated_at` | `timestamptz` | no | `now()` |

Unique: normalized `registration_number`. Index `status`. Current driver assignment is represented by `vehicle_driver_assignments`, not a mutable direct owner field.

### `vehicle_driver_assignments`

Effective-dated assignment history. Enforce at most one active vehicle per driver and at most one active driver per vehicle with separate partial unique indexes on `driver_id WHERE unassigned_at IS NULL` and `vehicle_id WHERE unassigned_at IS NULL`. Assignment and release are trusted operations; preserve prior rows rather than overwriting history.

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `driver_id` | `uuid` FK → `drivers.id` `ON DELETE RESTRICT` | no | Assigned driver |
| `vehicle_id` | `uuid` FK → `vehicles.id` `ON DELETE RESTRICT` | no | Assigned vehicle |
| `assigned_at` | `timestamptz` | no | `now()` |
| `assigned_by` | `uuid` FK → `profiles.id` `ON DELETE SET NULL` | yes | Trusted assigning actor |
| `unassigned_at` | `timestamptz` | yes | Null means currently active |
| `unassigned_by` | `uuid` FK → `profiles.id` `ON DELETE SET NULL` | yes | Actor releasing assignment |
| `created_at` | `timestamptz` | no | `now()` |

Require `unassigned_at IS NULL OR unassigned_at >= assigned_at`. Index historical lookup by `(driver_id, assigned_at DESC)` and `(vehicle_id, assigned_at DESC)`.

### `driver_documents`

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `driver_id` | `uuid` FK → `drivers.id` `ON DELETE CASCADE` | no | Owner record |
| `document_type` | `text` | no | `license`, `identity`, `address`, `other` |
| `storage_bucket` | `text` | no | Fixed private bucket name, e.g. `driver-documents` |
| `storage_path` | `text` | no | Random path; never a public URL |
| `status` | `text` | no | `pending`, `approved`, `rejected`, `expired`; default `pending` |
| `document_number_last4` | `text` | yes | Optional masked reference only |
| `expires_on` | `date` | yes | Expiry date |
| `reviewed_by` | `uuid` FK → `profiles.id` | yes | Administrator reviewer |
| `reviewed_at` | `timestamptz` | yes | Review time |
| `rejection_reason` | `text` | yes | Restricted, non-public explanation |
| `created_at`, `updated_at` | `timestamptz` | no | `now()` |

Unique: `(storage_bucket, storage_path)`. Index `(driver_id, status)` and `(expires_on)` when non-null.

### `vehicle_documents`

Same lifecycle and columns as `driver_documents`, with `vehicle_id uuid NOT NULL REFERENCES vehicles(id) ON DELETE CASCADE`, and document types such as `registration`, `insurance`, `permit`, `fitness`, `pollution`, `other`. Unique `(storage_bucket, storage_path)`; indexes `(vehicle_id, status)`, `expires_on`.

## 4. Auto stands and prepaid fares

### `auto_stands`

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `name` | `text` | no | Official stand name |
| `code` | `text` | no | Stable short identifier |
| `address` | `text` | yes | Public location description |
| `latitude`, `longitude` | `numeric(9,6)` | yes | Coordinates; require both or neither and valid ranges |
| `status` | `text` | no | `active`, `inactive`; default `active` |
| `created_by` | `uuid` FK → `profiles.id` | yes | Administrator |
| `created_at`, `updated_at` | `timestamptz` | no | `now()` |

Unique: `code`. Index `status`; optional PostGIS index if spatial queries are needed.

### `fare_rules`

Versioned fare configuration; historical records retain their applied snapshot. The approved PS-5 policy is ₹40.00 for the first 1.5 km, then proportional fare at the same rate; a 30% night surcharge applies according to the trusted backend-recorded actual ride start time in `Asia/Kolkata`. Daytime is 06:00 inclusive to 22:00 exclusive; nighttime is 22:00 inclusive to 06:00 exclusive. A night-starting ride receives the surcharge on the entire calculated fare. A daytime-starting ride remains daytime fare even if it crosses 22:00; fare category does not change after start. Routes over 10 km must be rejected by trusted backend logic. Store monetary policy and result values as PostgreSQL `numeric`/`decimal`, never floating-point types. Preserve full intermediate precision, apply the 30% surcharge to the full fare when applicable, and round only the final amount to two decimal places.

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `policy_scope` | `text` | no | `district`; PS-5 fare policy is district-wide |
| `base_fare` | `numeric(12,2)` | no | Approved base fare is `40.00` INR |
| `included_distance_km` | `numeric(8,3)` | no | Approved base distance is `1.500` km |
| `night_surcharge_percent` | `numeric(5,2)` | no | Approved value `30.00` |
| `night_window_start` | `time` | no | `22:00` local time |
| `night_window_end` | `time` | no | `06:00` local time |
| `timezone` | `text` | no | `Asia/Kolkata` |
| `max_route_distance_km` | `numeric(8,3)` | no | `10.000`; routes over this limit are rejected |
| `currency` | `char(3)` | no | `INR` |
| `effective_from` | `timestamptz` | no | Start, inclusive |
| `effective_until` | `timestamptz` | yes | End, exclusive |
| `status` | `text` | no | `draft`, `active`, `retired`; default `draft` |
| `created_by` | `uuid` FK → `profiles.id` | no | Administrator |
| `created_at`, `updated_at` | `timestamptz` | no | `now()` |

Unique: `(policy_scope, effective_from)`. Prevent overlapping active effective windows for the district with an exclusion constraint or trusted activation function. Index `(policy_scope, status, effective_from DESC)`. Fare changes require transport-authority approval before trusted activation; preserve approval attribution/reference with the versioned policy.

### `fare_records`

Immutable transaction/receipt record; fare creation and amount calculation happen in trusted server-side logic. Store every monetary amount as PostgreSQL `numeric`/`decimal` with scale 2 (recommended `numeric(12,2)`). A booking must preserve the applied fare policy version and calculation breakdown, including route distance, base fare inputs/result, authoritative backend-recorded `ride_started_at` timestamp, its `Asia/Kolkata` interpretation, night-window/surcharge decision, surcharge percentage/amount, final amount, currency, and calculation timestamp. Never trust a client-supplied ride start time or calculate trusted amounts in the frontend. Once the backend records ride start, the fare category is fixed for that ride. Do not round intermediate calculation values until the rounding rule is approved.

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `ride_booking_id` | `uuid` FK → `ride_bookings.id` `ON DELETE RESTRICT` | yes | Associated booking, when fare is ride-based |
| `fare_rule_id` | `uuid` FK → `fare_rules.id` `ON DELETE RESTRICT` | no | Applied rule |
| `stand_id` | `uuid` FK → `auto_stands.id` `ON DELETE RESTRICT` | no | Boarding stand |
| `driver_id` | `uuid` FK → `drivers.id` `ON DELETE RESTRICT` | no | Driver at transaction time |
| `vehicle_id` | `uuid` FK → `vehicles.id` `ON DELETE RESTRICT` | no | Vehicle at transaction time |
| `passenger_user_id` | `uuid` FK → `profiles.id` `ON DELETE SET NULL` | yes | Passenger, if authenticated |
| `origin_label`, `destination_label` | `text` | no | Transaction snapshot |
| `amount` | `numeric(12,2)` | no | Server-calculated final amount, `>= 0` |
| `route_distance_km` | `numeric(8,3)` | yes | Trusted actual road distance snapshot; must be `<= 10.000` for an accepted ride |
| `ride_started_at` | `timestamptz` | yes | Authoritative trusted backend timestamp; never client supplied |
| `night_surcharge_applied` | `boolean` | yes | Snapshot from `ride_started_at` interpreted in `Asia/Kolkata` |
| `base_amount` | `numeric(12,2)` | yes | Fare breakdown snapshot |
| `surcharge_amount` | `numeric(12,2)` | yes | Fare breakdown snapshot |
| `calculated_at` | `timestamptz` | yes | Trusted calculation timestamp |
| `currency` | `char(3)` | no | `INR` |
| `status` | `text` | no | `issued`, `voided`; default `issued`. Payment state is stored separately in `ride_payments` |
| `idempotency_key` | `uuid` | no | Client/server request deduplication key |
| `issued_at` | `timestamptz` | no | `now()` |

Unique: `idempotency_key`. Index `(driver_id, issued_at DESC)`, `(passenger_user_id, issued_at DESC)`, `(stand_id, issued_at DESC)`, `(status, issued_at DESC)`.

**Approved fare examples:** 10 km daytime fare is ₹266.67; 10 km nighttime fare is ₹346.67. These are policy examples, not permission for clients to submit an amount. Trusted backend logic must calculate from the approved versioned policy and persist its breakdown with the booking and fare receipt. The night-boundary decision is approved: use the trusted backend-recorded actual ride start time in `Asia/Kolkata`; 06:00 is daytime-inclusive, 22:00 is nighttime-inclusive, and the ride’s category remains fixed after start. Preserve full precision in intermediate calculations and round only the final result to two decimal places.

## 5. Night permits and QR

### `night_permits`

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `driver_id` | `uuid` FK → `drivers.id` `ON DELETE RESTRICT` | no | Applicant |
| `vehicle_id` | `uuid` FK → `vehicles.id` `ON DELETE RESTRICT` | no | Covered vehicle |
| `valid_from`, `valid_until` | `timestamptz` | no | Require `valid_until > valid_from` |
| `purpose` | `text` | no | Applicant reason, restricted |
| `status` | `text` | no | `pending`, `approved`, `rejected`, `revoked`, `expired`; default `pending` |
| `decision_by` | `uuid` FK → `profiles.id` | yes | Authorised traffic police decision maker |
| `decision_at` | `timestamptz` | yes | Decision time |
| `decision_note` | `text` | yes | Restricted administrative note |
| `created_at`, `updated_at` | `timestamptz` | no | `now()` |

Index `(driver_id, status)`, `(vehicle_id, status)`, `(status, valid_from, valid_until)`. Only an authorised active traffic police officer can approve, reject, or revoke a permit through trusted backend logic; administrator role does not confer this police operational permission.

Permit acceptance and any ride/dispatch operation requiring night authorization must be checked by trusted backend logic against current approved, unrevoked permit state, assigned driver/vehicle, permit validity interval, and the `Asia/Kolkata` night window (22:00 inclusive through 06:00 exclusive). Client-supplied permit state or time is not authoritative. Exact operational permit scope/eligibility beyond these checks is **PENDING** if not defined by the authority.

### `qr_credentials`

Store only a cryptographic hash of a randomly generated opaque bearer token. Deliver the raw token only at issuance; verification must be an authenticated Edge Function or equivalent trusted server operation. QR payload contains only a version and opaque token (or opaque credential ID plus token), never a name, phone, plate, permit details, or other personal data.

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `permit_id` | `uuid` FK → `night_permits.id` `ON DELETE CASCADE` | no | Credential purpose |
| `token_hash` | `bytea` | no | Hash of high-entropy token; unique |
| `status` | `text` | no | `active`, `revoked`, `expired`; default `active` |
| `issued_at` | `timestamptz` | no | `now()` |
| `expires_at` | `timestamptz` | no | Bounded lifetime; must be after issue |
| `revoked_at` | `timestamptz` | yes | Revocation time |
| `created_by` | `uuid` FK → `profiles.id` | yes | Trusted issuer |

Unique: `token_hash`; optionally one active credential per permit via partial unique index. Index `(permit_id, status)`, `expires_at`. Never put tokens in logs, analytics, URLs, or error messages. Verification checks hash, credential status/expiry, permit status/time window, and current driver/vehicle eligibility, returns the minimum necessary result, and rate-limits attempts. Reissue/revoke is audited.

## 6. Traffic enforcement

### `inspections`

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `officer_user_id` | `uuid` FK → `profiles.id` `ON DELETE RESTRICT` | no | Performing officer |
| `driver_id` | `uuid` FK → `drivers.id` `ON DELETE SET NULL` | yes | Inspected driver |
| `vehicle_id` | `uuid` FK → `vehicles.id` `ON DELETE SET NULL` | yes | Inspected vehicle |
| `stand_id` | `uuid` FK → `auto_stands.id` `ON DELETE SET NULL` | yes | Location, if applicable |
| `inspection_type` | `text` | no | `routine`, `permit_check`, `complaint_followup`, `other` |
| `result` | `text` | no | `compliant`, `issue_found`, `referred`, `incomplete` |
| `notes` | `text` | yes | Operational, restricted |
| `inspected_at` | `timestamptz` | no | `now()` |
| `created_at` | `timestamptz` | no | `now()` |

Index `(officer_user_id, inspected_at DESC)`, `(driver_id, inspected_at DESC)`, `(vehicle_id, inspected_at DESC)`, `(result, inspected_at DESC)`.

### `violations`

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `inspection_id` | `uuid` FK → `inspections.id` `ON DELETE SET NULL` | yes | Originating inspection |
| `officer_user_id` | `uuid` FK → `profiles.id` `ON DELETE RESTRICT` | no | Issuing officer |
| `driver_id` | `uuid` FK → `drivers.id` `ON DELETE SET NULL` | yes | Subject |
| `vehicle_id` | `uuid` FK → `vehicles.id` `ON DELETE SET NULL` | yes | Subject vehicle |
| `violation_code` | `text` | no | Rule/catalog code |
| `description` | `text` | no | Factual description |
| `fine_amount` | `numeric(10,2)` | no | `>= 0`, set from authorized rules |
| `currency` | `char(3)` | no | `INR` |
| `status` | `text` | no | `issued`, `contested`, `paid`, `waived`, `cancelled`; default `issued` |
| `issued_at` | `timestamptz` | no | `now()` |
| `due_at` | `timestamptz` | yes | Due time |
| `resolved_at` | `timestamptz` | yes | Resolution time |
| `resolution_note` | `text` | yes | Restricted note |
| `created_at`, `updated_at` | `timestamptz` | no | `now()` |

Index `(officer_user_id, issued_at DESC)`, `(driver_id, issued_at DESC)`, `(vehicle_id, issued_at DESC)`, `(status, issued_at DESC)`.

### `evidence`

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `inspection_id` | `uuid` FK → `inspections.id` `ON DELETE CASCADE` | yes | Related inspection |
| `violation_id` | `uuid` FK → `violations.id` `ON DELETE CASCADE` | yes | Related violation |
| `uploaded_by` | `uuid` FK → `profiles.id` `ON DELETE RESTRICT` | no | Uploader |
| `storage_bucket` | `text` | no | Fixed private bucket, e.g. `enforcement-evidence` |
| `storage_path` | `text` | no | Random object path |
| `media_type` | `text` | no | Allowlisted MIME type |
| `sha256` | `bytea` | yes | Integrity digest |
| `captured_at` | `timestamptz` | yes | Capture time, if known |
| `created_at` | `timestamptz` | no | `now()` |

Require at least one of inspection/violation. Unique `(storage_bucket, storage_path)`. Index `(inspection_id)`, `(violation_id)`, `(uploaded_by, created_at DESC)`.

## 7. Citizen services

### `grievances`

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `reference_number` | `text` | no | Unique public case reference; generated by trusted database default |
| `submitter_user_id` | `uuid` FK → `profiles.id` `ON DELETE RESTRICT` | no | Authenticated passenger; anonymous complaint intake is not approved |
| `category` | `text` | no | `driver_behaviour`, `overcharging`, `unsafe_driving`, `refusal`, `permit_qr_issue`, `other` |
| `subject` | `text` | no | Short title |
| `description` | `text` | no | User report; treat as private personal data |
| `fare_record_id` | `uuid` FK → `fare_records.id` `ON DELETE SET NULL` | yes | Optional related fare |
| `ride_booking_id` | `uuid` FK → `ride_bookings.id` `ON DELETE SET NULL` | yes | Optional related ride |
| `related_driver_id` | `uuid` FK → `drivers.id` `ON DELETE SET NULL` | yes | Optional subject |
| `status` | `text` | no | `submitted`, `under_review`, `action_required`, `resolved`, `rejected`; default `submitted` |
| `assigned_to` | `uuid` FK → `profiles.id` `ON DELETE SET NULL` | yes | Assigned authorised staff member |
| `resolved_at` | `timestamptz` | yes | Resolution time |
| `created_at`, `updated_at` | `timestamptz` | no | `now()` |

Index `(submitter_user_id, created_at DESC)`, `(status, created_at DESC)`, `(assigned_to, status)`.

### `grievance_updates`

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `grievance_id` | `uuid` FK → `grievances.id` `ON DELETE CASCADE` | no | Case |
| `author_user_id` | `uuid` FK → `profiles.id` `ON DELETE SET NULL` | yes | Author (null for system update) |
| `update_type` | `text` | no | `comment`, `status_change`, `assignment`, `system` |
| `body` | `text` | yes | Private case update |
| `old_status`, `new_status` | `text` | yes | Populate for status change |
| `visibility` | `text` | no | `public_to_participants`, `staff_only`; default `public_to_participants` |
| `created_at` | `timestamptz` | no | `now()` |

Index `(grievance_id, created_at)`, `(author_user_id, created_at DESC)`.

### `notifications`

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `user_id` | `uuid` FK → `profiles.id` `ON DELETE CASCADE` | no | Recipient |
| `notification_type` | `text` | no | Allowlisted event type |
| `title` | `text` | no | Short safe text |
| `body` | `text` | yes | Avoid sensitive details in push payload |
| `entity_type` | `text` | yes | Allowlisted related entity type |
| `entity_id` | `uuid` | yes | Related record ID |
| `read_at` | `timestamptz` | yes | Null until read |
| `created_at` | `timestamptz` | no | `now()` |

Index `(user_id, created_at DESC)`, partial `(user_id, created_at DESC) WHERE read_at IS NULL`.

### `emergency_reports`

Restricted emergency report metadata, separate from routine complaints. It records authenticated reporter, optional ride, type, description, optional coordinate pair, assigned responder, timestamps, and the approved statuses `reported`, `received`, `investigating`, and `resolved`. Reporter and assigned police responder access is row-scoped; administrator access is oversight. Response authority, service levels, escalation, and operational procedures are **PENDING**. Emergency submission is not a replacement for official emergency services.

## 7A. Ride booking, offers, fares, OTP, and payment (approved workflow foundation)

### `ride_bookings`

The implemented `ride_bookings` record links passenger and assigned driver/vehicle/assignment, pickup/drop-off snapshots, trusted road distance/provider, status, cancellation attribution, fare-rule ID/version and fare snapshot. The 10 km cap is enforced by the database constraint and trusted operation; exactly 10 km is allowed. Routing unavailability produces a retryable rejection without straight-line fallback. The authoritative ride-start timestamp is recorded by trusted OTP verification. Status values are `requested`, `offering`, `awaiting_passenger_confirmation`, `confirmed`, `in_progress`, `completed`, `cancelled`, `routing_unavailable`, and `no_driver_available`. Remaining cancellation eligibility, post-confirmation fees, no-show handling, completion actor and dispute window are **PENDING**.

### `ride_offers`

Each offer references one booking, driver and assigned vehicle, with offer/response/expiry timestamps and status. Offer eligible verified online drivers within 10 km of pickup **sequentially, nearest first**, with a **30-second response timeout per offer**. Expired/non-responded offers must not become accepted. A driver receives at most one offer for a booking. Exact retry count and behavior when no driver accepts are **PENDING**.

Passenger confirmation is separate from driver offer acceptance. After an offer is accepted by a driver, the passenger gets **2 minutes** to confirm; if the passenger does not confirm before expiry, that offer/booking confirmation attempt expires. Further retry behavior after passenger timeout is **PENDING**.

### Fare snapshot and actual road distance

Use a versioned, district-wide fare policy. The approved formula, INR `numeric` storage, 10 km cap, and night-start category rules above apply. Persist the policy ID/version, actual road distance, trusted backend-recorded ride start timestamp, Asia/Kolkata classification, formula inputs, base fare, surcharge decision/amount, final fare, currency, and calculation timestamp with each booking. Transport-authority approval is required before a fare policy change is activated. If trusted road routing is unavailable, temporarily reject the request and ask the passenger to retry; do not substitute straight-line distance or accept client-provided distance.

### `ride_otp_challenges`

Pickup verification only. Generate a cryptographically secure six-digit OTP; store a secure hash, booking FK, creation/expiry, attempt count, status, and consumed/invalidated timestamps. OTP expires after **5 minutes**; allow at most **5 incorrect attempts**; issuing a resend invalidates the previous OTP immediately. Only the assigned driver can submit it. Generate, deliver, verify and consume only through trusted backend logic; never store/log the raw OTP or accept client assertions of successful verification. Delivery channel, resend rate limit, and whether a booking can be retried after lockout are **PENDING**.

### `ride_payments`

Keep ride confirmation and payment as separate state machines. Support **UPI through Razorpay** and **cash**. Store booking FK, amount in INR numeric(12,2), method, provider/payment reference where applicable, payment state, and trusted timestamps/actor attribution. UPI state changes require trusted Razorpay signature/webhook verification; failed UPI leaves the booking unconfirmed and never automatically changes to cash. Driver records cash collection after ride completion; notify the passenger and allow a dispute. Corrections require an authorised audited action. Refund policy and the relationship between pre-confirmation UPI amount and actual ride-start fare remain **PENDING**. Never store UPI PINs, credentials, or payment secrets.

### Cancellation and completion

Both driver and passenger cancellation paths must be represented with actor and timestamp and checked against booking state by trusted logic. Driver cancellation before passenger confirmation may move to the next candidate; passenger cancellation before driver confirmation has no penalty. Record repeated driver cancellations for review. After ride start, disputes require authorised review. Completion must be a trusted state transition with start/end timestamps and fare snapshot preserved. Other cancellation eligibility, post-confirmation fees, no-show handling, evidence, and dispute rules remain **PENDING**; do not infer them in migrations.

## 8. Administration and security

### `audit_logs`

Append-only record of sensitive administrative and police actions. Never store credentials, raw QR tokens, full document contents, or unnecessary personal data.

| Column | Type | Null | Default / meaning |
|---|---|---:|---|
| `id` | `uuid` PK | no | `gen_random_uuid()` |
| `actor_user_id` | `uuid` FK → `profiles.id` `ON DELETE SET NULL` | yes | Authenticated actor |
| `actor_role` | `text` | yes | Role at action time |
| `action` | `text` | no | Allowlisted action name |
| `entity_type` | `text` | no | Allowlisted table/entity |
| `entity_id` | `uuid` | yes | Target record |
| `before_data`, `after_data` | `jsonb` | yes | Redacted change summary, not full sensitive row |
| `request_id` | `text` | yes | Correlation ID |
| `ip_hash` | `bytea` | yes | Optional keyed hash, subject to retention policy |
| `created_at` | `timestamptz` | no | `now()` |

Index `(actor_user_id, created_at DESC)`, `(entity_type, entity_id, created_at DESC)`, `(action, created_at DESC)`. Insert through trusted triggers/server functions; deny UPDATE/DELETE to application roles. Define retention, access, and export controls.

## 9. Relationships

- `auth.users` 1:1 `profiles`; profile 1:many `user_roles`.
- Profile 1:0..1 `drivers`; driver 1:many assignment-history rows, `driver_documents`, `night_permits`, and fare/inspection/violation records. At most one assignment row is active for a driver and at most one is active for a vehicle.
- Stand 1:many `fare_records` and optional inspections. Fare rules are district-wide and are not stand-specific.
- Fare rule 1:many fare records; each ride-based record references its booking and snapshots route, amount, currency, driver, vehicle, stand (if applicable), ride start, surcharge decision, and calculation time.
- Permit 1:many QR credential history; permit belongs to one driver and vehicle.
- Inspection 1:many violations/evidence; violation 1:many evidence.
- Profile 1:many grievances, updates, notifications; grievance 1:many updates.
- Audit actor points to profile, while entity references remain polymorphic to avoid coupling audit retention to operational row deletion.

## 10. Supabase Auth, roles, and RLS

`profiles.id` references `auth.users.id`. On signup, a trusted database trigger or server-side provisioning operation creates the profile using validated Auth claims. Keep `profiles.email` synchronized through trusted logic if it is needed. Auth sessions identify `auth.uid()`; application queries join `user_roles` to check the single active grant (`revoked_at IS NULL`). Provide small security-definer helper functions only when needed, with fixed `search_path`, minimal grants, and careful recursion avoidance. Never allow a user to grant themselves a role or set privileged role claims.

Role changes are authoritative in PostgreSQL. RLS and trusted operations must consult the current active role row rather than relying on potentially stale JWT role claims. Revocation/replacement affects subsequent database authorization checks immediately. Cross-device session invalidation on role changes is approved and required: trusted role operations must invalidate sessions on all devices or use an equivalent centrally enforced authorization-version check. Clients reload active role state and clear stale role UI. UI refresh is not the security control: every API/table operation remains protected by RLS.

Enable RLS on every application table. Revoke broad default table privileges and grant only required operations. Policies should use `auth.uid()` and active `user_roles`, with carefully scoped helper functions. Client-side role checks are UX only. Service role keys stay server-side; Edge Functions validate caller identity and authorization before privileged work. Use least privilege and test both allowed and denied cases when implementing policies.

| Role | RLS and operation requirements |
|---|---|
| **System Administrator** | Oversight-read profiles, driver/vehicle review records, permits, complaints and enforcement as explicitly permitted; perform approved administrator verification and assignment work through trusted audited operations; propose district fare changes; read audit logs. Cannot approve/reject/revoke night permits, silently override police enforcement, or self-assign roles. Fare activation requires the pending transport-authority approval process. |
| **Traffic Police Officer** | Read minimum driver/vehicle/permit/QR verification fields; use short-lived inspection-bound grants to inspect exact private driver/vehicle documents; create own inspections, violations, evidence and enforcement actions; approve/reject/revoke night permits through trusted operations; read assigned complaints and own/operational enforcement records. No user-role grants or fare-rule/stand administration. |
| **Auto Driver** | Read/update safe own profile; read/update own driver and vehicle submissions while pending; upload/read own document status and permitted files; read own fares, permits, and notifications; create permit applications and view own grievance/updates. Cannot set verified/approved statuses, modify fare rules/records, or inspect other users. |
| **Citizen / Passenger** | Read/update safe own profile; create grievances and read own grievance plus participant-visible updates; read own notifications and fare receipts. May create/read own fare association when authenticated. No access to driver documents, enforcement evidence, other users’ records, role data, audit logs, or permit administration. |

Apply row policies per table, not just per role: ownership checks for self-service; staff-only read policies for sensitive fields/tables; restrict UPDATE with column-level grants or server functions so owners cannot alter status, reviewer, amount, actor, assignment, or audit fields. Use views/RPCs that expose only safe columns where role-specific field filtering is needed (RLS controls rows, not individual columns).

### Table-level policy summary

- `profiles`: self read/update safe fields; administrator staff access. `user_roles`: a user may read their own active role; all client writes are denied and only a trusted audited assignment/replacement/revocation path writes. The partial unique active-user index enforces one active role.
- `drivers`, `vehicles`: driver owner sees/submits own; administrators review/manage; police receives limited operational read. Documents: owner and authorized admin only, with explicit private object policies.
- `auto_stands`, active district-wide `fare_rules`: authenticated/public read only if product policy allows; administrator may propose changes, but activation requires approved transport-authority authorization through trusted logic. `fare_records`: passenger and owning driver read relevant receipt; trusted server creates/changes payment state; administrator scoped support access.
- `night_permits`: owner reads/applies; authorised police decide through trusted logic; admin oversight is read-only. `qr_credentials`: no general table read or token hash access; only trusted issuance/revocation/verification functions.
- `inspections`, `violations`, `evidence`: issuing officer read/write own allowed records; authorized police operational read; admin oversight read. Evidence metadata and objects are private.
- `vehicle_driver_assignments`: driver sees own history; authorized administrator manages assignments; police receives only minimum current assignment fields needed operationally. Assignment history is not client-editable.
- `ride_bookings`, `ride_offers`, `ride_otp_challenges`, `ride_payments`: passenger/driver participant-scoped reads; trusted backend controls route validation, sequential offers, passenger confirmation, ride start/completion, OTP operations, fare snapshots, and payment state. Never expose OTP hashes or cross-user location/payment details.
- `emergency_reports`: reporter and specifically authorized responders only, with minimal location and sensitive details; broad role access is not implied.
- `grievances`, `grievance_updates`: submitter sees own case and participant-visible updates; assigned authorized staff sees case; staff-only updates hidden from submitter; only authorized staff changes status/assignment.
- `notifications`: recipient only; trusted server creates. `audit_logs`: no ordinary user access; limited security/admin read; trusted insert only and no client update/delete.

## 11. Private Supabase Storage

Use private buckets such as `driver-documents`, `vehicle-documents`, and `enforcement-evidence`. Do not make these buckets public. Store bucket and object path in metadata; use random, non-guessable paths scoped by entity IDs. Storage object policies must check authenticated ownership and role against the corresponding database record. Allow upload only to an owner’s pending submission or an authorized officer’s evidence case; allow downloads only to the owner and designated reviewers/officers. Issue short-lived signed URLs only after application authorization, and never persist signed URLs. Validate size and MIME type, scan uploads where available, and avoid embedding sensitive identifiers in filenames.

## 12. Trusted business logic and operational notes

Fare creation/calculation, payment confirmation, QR token issue/verify/revoke, role grants, document approval, permit decisions, and sensitive status transitions must run in trusted server-side logic (Supabase Edge Functions and/or tightly scoped database functions). The client must not submit a trusted fare amount or mark itself paid/verified/approved. Make operations idempotent, validate current state in a transaction, and append an audit event for administrative and police actions. Do not log tokens or document contents.

This document contains the design specification and, in Section 14, a repository migration map. Local retention/legal requirements, exact violation catalog, anonymous grievance rules, staff access decisions beyond the explicit assigned-case policy, and operational transition functions still require review.

## 14. Implemented migration map (M1–M9)

The following records the current repository migration design. It is not evidence that these migrations were applied to a Supabase project.

| Migration | Tables and main responsibilities |
|---|---|
| M1 `20261229170000_identity_and_roles.sql` | `profiles` linked to `auth.users`; `user_roles` with canonical roles and at most one non-revoked assignment per account. No role bootstrap is seeded. |
| M2 `20261229180000_driver_vehicle_management.sql` | `drivers`, `vehicles`, `driver_documents`, `vehicle_documents`, review histories, and `vehicle_driver_assignments`; private driver/vehicle document buckets and owner/admin baseline policies. |
| M3 `20261229190000_stands_and_fare_policy.sql` | `auto_stands`, district-scoped versioned `fare_rules`, fare calculation function and protection of a proposed/activated version’s pricing fields. Admin-facing client access is read-only; policy writes remain trusted-server-only. |
| M4 `20261229200000_night_permits_and_qr.sql` | `night_permits`, `night_permit_review_history`, `qr_credentials`, and `night_permit_verifications`; police decision, QR regeneration and officer-attributed QR verification functions are service-role-only. QR token hashes only; one active credential per driver. |
| M5 `20261229210000_bookings_offers_rides_otp.sql` | `driver_presence`, `ride_bookings`, `ride_offers`, `ride_cancellations`, `ride_state_history`, and `ride_otp_challenges`; trusted booking, offer confirmation, fare-at-start and pickup OTP functions. |
| M6 `20261229220000_payments.sql` | Immutable `fare_records` plus `ride_payments`, `payment_attempts`, `payment_status_history`, and `payment_disputes`; UPI provider references and cash collection are separate from ride confirmation. |
| M7 `20261229230000_police_enforcement.sql` | `inspections`, `violations`, `enforcement_actions`, `enforcement_action_history`, and `evidence`; private `enforcement-evidence` bucket. |
| M8 `20261230000000_citizen_services_and_emergency.sql` | `grievances`, `grievance_updates`, `grievance_evidence`, `emergency_reports`, `emergency_report_evidence`, `notifications`, and `notification_deliveries`; private `complaint-evidence` bucket. |
| M9 `20261230010000_audit_and_document_access.sql` | `audit_logs`, `security_events`, and inspection-bound `document_access_grants`; audit triggers and police Storage read policies for the exact driver/vehicle documents under an active grant. |

### Implemented business and security details

- Fare records are district-wide, versioned and in INR. M5 selects an active fare rule at booking creation, stores its ID/version and policy inputs, then M5 records the backend ride start and calculates the night category and final fare using that same rule. M3 uses PostgreSQL `NUMERIC`, the approved ₹40/1.5 km formula, the approved 30% surcharge and one final two-decimal rounding operation. Intermediate base and surcharge amounts remain numeric full-precision values. A route of exactly 10 km is allowed; greater or unverified route distance is rejected.
- Route provider output and current driver proximity are trusted-backend inputs. Proximity uses a Haversine calculation only to order candidate drivers; it is never used as route fare distance. An unavailable route is rejected for retry and is not replaced by straight-line distance.
- Sequential offer data enforces one offer per driver/booking, 30-second driver response windows, one open offer per booking/driver and two-minute passenger confirmation windows. Ride status/offer writes are service-role-only. An active-booking unique index limits each passenger to one active booking and each driver to one confirmed/in-progress ride.
- The pickup OTP table stores a byte hash only, allows one active challenge per booking, sets five-minute expiry, counts up to five wrong attempts and invalidates an active challenge on resend. It is not a completion OTP. Issuance/verification and ride start are service-role-only. Cryptographic OTP generation, secure hash choice, delivery and rate limiting belong in the future Edge Function.
- At passenger confirmation, trusted logic rechecks driver, vehicle, assignment and the current night permit when the local time is in the night window. At OTP-confirmed ride start, it records the authoritative timestamp and rechecks the permit against that timestamp, then writes the fare version and calculation snapshot. Police alone can make permit decisions through the trusted operation.
- Payments use numeric INR amounts and separate payment, attempt and history records. Clients cannot mark UPI successful. Razorpay order creation, signature verification, webhook idempotency, secrets and delayed-event handling remain Edge Function responsibilities. Cash collection has a trusted operation that requires a completed ride and its assigned driver. Passengers can submit payment disputes; corrections remain trusted and audited.
- Enforcement decisions are attributed to an active police officer and have a review history. An active driver suspension immediately sets the driver offline; an active vehicle restriction suspends the vehicle so it cannot receive new ride offers. Admin RLS access is oversight read access, and does not itself authorize changing police decisions. The `enforcement-evidence` and `complaint-evidence` buckets are private. Complaint/evidence object bytes are mediated by trusted backend authorization; no public URLs are designed.
- Complaint categories are `driver_behaviour`, `overcharging`, `unsafe_driving`, `refusal`, `permit_qr_issue`, `other`; complaint statuses are `submitted`, `under_review`, `action_required`, `resolved`, `rejected`. Emergency reports use `reported`, `received`, `investigating`, `resolved`. Notifications persist in-app records independently of delivery attempts and are recipient-scoped.
- M9 audits role assignment/revocation, driver and vehicle reviews, permit decisions, QR issue/revocation, fare-rule changes, ride-state transitions, payment-state transitions, enforcement history, complaint updates, and document-access grants/revocations. Audit and sensitive tables do not grant ordinary clients write access. Audit payloads intentionally omit document paths, OTP/QR hashes and provider secrets.
- Police document access is an exact-document, inspection-bound, expiring and revocable grant. Police must be the officer on the inspection; active role and grant expiry are rechecked by the metadata and `storage.objects` policies. Buckets remain private. Do not issue a signed URL with a lifetime that exceeds the grant; prefer authenticated Storage reads so RLS is evaluated.

### Implementation items still pending

- The first-admin verification/operator workflow, transport-authority identity and activation procedure, and the exact authority user ID are not implemented or seeded.
- Edge Functions are not yet present. They must authenticate the caller, enforce request rate limits, serialize offer/booking transitions, issue opaque QR and cryptographic OTP values, process Razorpay callbacks, create notification deliveries, enforce upload constraints, and write trusted audit/context fields.
- An approved UPI charge amount/timing is unresolved: the master workflow says UPI failure leaves a booking unconfirmed, while final night/day classification and authoritative fare are based on the actual ride start. A pre-confirmation payment cannot yet know that final fare. Do not treat an estimated amount as final or silently collect a different amount; product/payment authority approval is required.
- The schema records offer deadlines and state but does not itself run a scheduler or send offers. Retry/no-driver UX, exact cancellation eligibility and post-start dispute outcomes still require trusted workflow implementation. Cancellation fees remain undefined.
- Cash/UPI payment status transition orchestration, refund review and correction authority remain trusted integration work. No automatic refund policy is defined.
- Complaint evidence object access, notification channel credentials, push/email/SMS dispatch, retry scheduling and official emergency response procedures remain future integrations. Emergency reports are not represented as a replacement for official emergency services.
- Retention values are proposed defaults only and need authority/legal approval: ride/fare 3 years; complaint/violation/inspection 3 years; audit 5 years; expired OTP 24 hours; detailed GPS 30 days. This migration set does not implement deletion jobs or legal holds. Detailed GPS history is not created; only current presence is represented.
- Session revocation across devices is not accomplished by changing `user_roles`. The trusted role-management integration must invalidate Supabase Auth sessions on all devices or enforce an equivalent centrally checked authorization version. M1 retains this as a requirement.

## 13. Additional approved privacy, suspension, notification, and retention requirements

- Location: retain only pickup/drop-off and operationally necessary route data. No continuous/background driver tracking is approved here. Exact precision, visibility, sampling, deletion, and emergency-location rules are **PENDING**.
- Document expiry: evaluate `expires_on` in trusted logic and expose expired status; expired required documents cannot be treated as valid. Whether expiry automatically suspends driver/vehicle eligibility, notice/grace period, and reinstatement process are **PENDING** authority approval.
- Suspension: status changes must be trusted, attributed, audited, and immediately affect eligibility for offers, rides, permits, and relevant operations. Suspension grounds, notice, appeal, duration, and which role may suspend each entity are **PENDING**.
- Complaints: preserve private grievance/update visibility rules. Anonymous intake, identity disclosure, staff assignment, escalation deadlines, and retention durations remain **PENDING**.
- Notifications: create only from trusted events and expose only recipient-owned notifications. Delivery channels, retries, device-token storage, and retention durations are **PENDING**.
- Retention: proposed defaults are **PENDING authority/legal approval**: ride/fare records 3 years; complaints/violations/inspections 3 years; audit logs 5 years; expired OTP records 24 hours; detailed GPS history 30 days. These are not legally approved retention rules. Approve deletion/anonymization, legal hold, and backup expiry before production.
- Role changes: cross-device session invalidation is approved. Trusted role replacement/revocation must invalidate existing sessions on all devices (or use an equivalent centrally enforced authorization-version check) and clients must reload the active role. RLS remains the immediate data-access boundary.
