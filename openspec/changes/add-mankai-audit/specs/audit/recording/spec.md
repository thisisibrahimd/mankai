# Spec Delta

## Purpose

Defines how application code records audit events through the recorder component: construction, the call signature, how actors, targets and tenants are resolved, the diff helper, and which errors the gem raises.

## ADDED Requirements

### Requirement: Recorder construction
`Mankai::Audit::Recorder.new` SHALL take keywords `store:` (required), `context:` (default `ContextScope.new`), `redact_keys:` (default `DEFAULT_REDACT_KEYS`), `max_payload_bytes:` (65536), `retention_period:` (nil), `clock:` (`-> { Time.now }`) and `instrumenter:` (`Instrumenter::NULL`), validate each as design.md "Recorder" lists, and raise `ConfigurationError` naming the first invalid one.

#### Scenario: Store missing methods
- **WHEN** `Recorder.new(store: Object.new)` is called
- **THEN** `Mankai::Audit::ConfigurationError` is raised with a message naming the missing methods, starting `store must respond to`

#### Scenario: Invalid payload limit
- **WHEN** `Recorder.new(store: store, max_payload_bytes: 0)` is called
- **THEN** `Mankai::Audit::ConfigurationError` is raised with a message starting `max_payload_bytes must be`

### Requirement: Record call signature
`Recorder#record` SHALL accept only the keywords `action:` (required), `actor:`, `target:`, `changes:`, `metadata:` and `tenant_id:`. It SHALL build the event, append it to the store, publish `mankai.audit.record`, and return the stored event with `chain_key`, `sequence`, `prev_hash` and `event_hash` set.

#### Scenario: Successful record
- **WHEN** a caller invokes `recorder.record(action: "user.updated", actor: {type: "User", id: 1}, target: {type: "User", id: 7})` on an empty memory store
- **THEN** the returned event has `sequence` 1, `chain_key` `"__global__"` and a 64-character lowercase hex `event_hash`
- **AND** the store's `events` contains exactly that event

### Requirement: Actor resolution
The `actor:` argument SHALL accept a `Mankai::Audit::Actor`, a Hash with keys `type` and `id` (Symbol or String keys), or nil. When nil, the recorder SHALL use the current context's actor. Any other value SHALL raise `InvalidEventError` with a message starting `invalid actor:`.

#### Scenario: Explicit actor overrides context
- **WHEN** the context actor is User 1 and the caller passes `actor: Mankai::Audit::Actor::SYSTEM`
- **THEN** the event's `actor_type` is `"system"` and `actor_id` is nil

#### Scenario: Context actor used
- **WHEN** the context actor is `{type: "User", id: "1"}` and the caller passes no actor
- **THEN** the event's `actor_type` is `"User"` and `actor_id` is `"1"`

### Requirement: Target resolution
The `target:` argument SHALL accept nil, a `Mankai::Audit::Target`, a Hash with `type` and `id`, or any object. For other objects, the recorder SHALL use `audit_target_type` and `audit_target_id` when the object responds to both; otherwise the last `::` segment of the object's class name as type and `object.id.to_s` as id.

#### Scenario: ROM struct target
- **WHEN** the target is a `Main::Structs::User` instance whose `id` is 7
- **THEN** the event has `target_type` `"User"` and `target_id` `"7"`

#### Scenario: Custom target naming
- **WHEN** the target responds to `audit_target_type` returning `"Account"` and `audit_target_id` returning `"acc_9"`
- **THEN** the event has `target_type` `"Account"` and `target_id` `"acc_9"`

#### Scenario: Object without id
- **WHEN** the target responds to neither `id` nor both audit target methods
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid target:`

### Requirement: Tenant resolution
The event's `tenant_id` SHALL be the `tenant_id:` argument when it is neither nil nor `""`, otherwise the current context's `tenant_id`, otherwise nil. The request fields (`request_id`, `ip_address`, `user_agent`) SHALL come only from the current context.

#### Scenario: Context tenant used
- **WHEN** the context tenant is `"acme"` and the caller passes no `tenant_id:`
- **THEN** the event's `tenant_id` is `"acme"`

### Requirement: Validation errors raise before storing
Every field rule in audit/event-model SHALL be checked before the store is called. A violation SHALL raise `InvalidEventError` and leave the store unchanged.

#### Scenario: Invalid action
- **WHEN** a caller passes `action: "bad"`
- **THEN** `Mankai::Audit::InvalidEventError` is raised and the store's `events` is unchanged

### Requirement: Store failures raise
When the store raises a `StandardError` that is not a `Mankai::Audit::Error` during `append`, the recorder SHALL raise `Mankai::Audit::StoreError` whose `cause` is the original error and whose message is `could not append audit event: <class>: <message>`. Recording SHALL never fail silently, so a business transaction around it rolls back.

#### Scenario: Database unavailable
- **WHEN** the store raises `Sequel::DatabaseConnectionError` with message `connection refused`
- **THEN** `recorder.record` raises `Mankai::Audit::StoreError` with message `could not append audit event: Sequel::DatabaseConnectionError: connection refused` and `cause` set to the Sequel error

### Requirement: Other store failures raise
When the store raises during `query`, `history`, `verify`, `chain_heads` or `purge`, the recorder SHALL re-raise a `Mankai::Audit::Error` unchanged and wrap any other `StandardError` in `StoreError` with message `audit store failed: <class>: <message>` and the original as `cause`.

#### Scenario: Corrupt row on query
- **WHEN** a stored metadata text no longer parses and `query` reads that row
- **THEN** `Mankai::Audit::StoreError` is raised with a message starting `audit store failed: JSON::ParserError`

### Requirement: Error class hierarchy
The gem SHALL define `Mankai::Audit::Error < StandardError` and its subclasses `ConfigurationError`, `InvalidEventError`, `StoreError` and `RetentionError`. Every error the gems raise on purpose SHALL be one of these, except `ArgumentError` for invalid Ruby method arguments (`query`, `history`, `verify`, `purge`, `diff`, `ContextScope#with`, and the test helpers), with the messages in design.md.

#### Scenario: Rescuing all gem errors
- **WHEN** a caller rescues `Mankai::Audit::Error`
- **THEN** ConfigurationError, InvalidEventError, StoreError and RetentionError are all caught

### Requirement: Diff helper
`Mankai::Audit.diff(before, after, only: nil, except: nil)` SHALL accept nil (treated as `{}`), Hashes or objects responding to `to_h` (raising `ArgumentError` otherwise, or for invalid `only:`/`except:`), stringify top-level keys, and return `name => [before_value, after_value]` for every key whose values differ by `!=`, including keys present on one side only (the missing side is nil), sorted by key. `only` is applied before `except`.

#### Scenario: Changed attributes only
- **WHEN** `Mankai::Audit.diff({name: "Jane", age: 30}, {name: "Janet", age: 30})` is called
- **THEN** it returns `{"name" => ["Jane", "Janet"]}`

#### Scenario: Excluding timestamps
- **WHEN** `diff` is called with `except: [:updated_at]` and only `updated_at` differs
- **THEN** it returns `{}`

### Requirement: Thread safety
One recorder SHALL be safe to share between threads, as Hanami 3 memoizes components; it SHALL hold no per-request state.

#### Scenario: Concurrent recording on PostgreSQL
- **WHEN** 10 threads each record 50 events to one chain through one recorder and the SQL store
- **THEN** the chain holds sequences 1 to 500 with no gaps and `verify` reports no failures

