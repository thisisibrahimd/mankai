# Spec Delta

## Purpose

Defines explicit version recording operations (`record_create`, `record_update`, `record_destroy`, `record_restore`), optimistic concurrency checks, tenant scoping, error hierarchy, and thread safety.

## ADDED Requirements

### Requirement: Recorder construction
`Mankai::History::Recorder.new` SHALL accept `store:` (required), `context:` (`ContextScope.new`), `policies:` (`{}`), `default_except:` (`DEFAULT_IGNORED_KEYS`), `default_redact_keys:` (`DEFAULT_REDACT_KEYS`), `skip_unchanged:` (`true`), `max_payload_bytes:` (`262_144`), `clock:` (`-> { Time.now }`), and `instrumenter:` (`Instrumenter::NULL`), validating each in order and raising `ConfigurationError` on invalid values.

#### Scenario: Store missing required methods
- **WHEN** `Recorder.new(store: Object.new)` is called
- **THEN** `Mankai::History::ConfigurationError` is raised with message starting `store must respond to`

### Requirement: Recording create, update, destroy, and restore
`record_create`, `record_update`, `record_destroy`, and `record_restore` SHALL reject `Array`/`Enumerator` or non-Hash-like inputs (`InvalidVersionError`), compute `changes` omitting `nil → nil` pairs, and return `Success(Version)` (or `Success(nil)` on unchanged `record_update` when `skip_unchanged` is true). `record_destroy` SHALL store `state: nil`; `record_restore` SHALL set `restored_from_version` and never skip.

#### Scenario: Lifecycle of a record
- **WHEN** a caller calls `record_create`, `record_update`, `record_destroy`, and `record_restore(from_version: 2)` for Document 7
- **THEN** four versions are stored with versions 1, 2, 3, and 4, event names `"create"`, `"update"`, `"destroy"`, `"restore"`, version 3 has `state: nil`, and version 4 has `restored_from_version: 2`

#### Scenario: Array state rejected
- **WHEN** `record_create(doc, state: [1, 2])` is called
- **THEN** `Mankai::History::InvalidVersionError` is raised

### Requirement: Secret change detection on update
When a redacted top-level attribute or a nested redacted leaf changes between `before` and `after` in `record_update`, the recorder SHALL detect the change without exposing raw secrets and store redacted placeholders in `changes` and `state`. Symbol-vs-String key differences on unchanged nested redacted Hashes SHALL NOT cause spurious diffs.

#### Scenario: Rotating a password
- **WHEN** `record_update` is called with `before: {password_digest: "h1"}` and `after: {password_digest: "h2"}`
- **THEN** a new version is recorded with `changes: {"password_digest" => ["[REDACTED]", "[REDACTED]"]}` and `redacted_fields: ["password_digest"]`

### Requirement: Optimistic concurrency with expected_version
Recording methods SHALL validate `expected_version:` (`nil` or non-negative Integer, else `ArgumentError`) before any `skip_unchanged` short-circuit. Whenever a write executes, the store SHALL verify `current_version == expected_version` atomically under its per-item lock and return `Failure(:version_conflict)` without storing anything on mismatch. When `skip_unchanged` skips a no-op update, no write occurs and `Success(nil)` is returned.

#### Scenario: Stale expected_version rejected
- **WHEN** Document 7 is at version 2 and `record_update` is called with changed attributes and `expected_version: 1`
- **THEN** it returns `Failure(:version_conflict)` and version 2 remains the latest

### Requirement: Tenant validation and error hierarchy
Fallback to context fields SHALL use explicit `.nil?` checks (never `||`, so `false` raises `InvalidVersionError`). Empty String `""` or `"__global__"` as `tenant_id` SHALL raise `InvalidVersionError`. The gem SHALL define `Mankai::History::Error < StandardError` with subclasses `ConfigurationError`, `InvalidVersionError`, and `StoreError`. Unexpected store `StandardError`s SHALL be wrapped in `StoreError` with `cause` preserved.

#### Scenario: Empty or reserved tenant rejected
- **WHEN** `record_create` is called with `tenant_id: ""`, `tenant_id: false`, or `tenant_id: "__global__"`
- **THEN** `Mankai::History::InvalidVersionError` is raised and nothing is stored

#### Scenario: Store failure wraps cause
- **WHEN** the store raises `Sequel::DatabaseConnectionError` during `record_create`
- **THEN** `Mankai::History::StoreError` is raised with `cause` set to the Sequel error

### Requirement: Thread safety
A single `Recorder` instance SHALL hold no per-request mutable state and SHALL be safe to share across concurrent threads.

#### Scenario: Concurrent updates to one item
- **WHEN** 5 threads each record 20 updates to Document 7 through one recorder
- **THEN** the item has gapless versions 1 through 100
