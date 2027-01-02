# Spec Delta

## Purpose

Defines the pluggable store contract for `mankai-history` and the thread-safe in-memory store used in tests and development.

## ADDED Requirements

### Requirement: Store contract
A store SHALL implement `append`, `versions`, `fetch`, `latest`, `at`, `query`, and `prune` with the exact parameter shapes and wire types in design.md "Store Contract & Memory Store" (Symbol-keyed `filters`, 27-char `TIME_FORMAT` Strings for `time`/`from`/`to`/`before`, `Cursor` for `after`, and `version.version == nil` on `append`). `Recorder.new` SHALL check that the store responds to all seven methods, raising `ConfigurationError` otherwise.

#### Scenario: Incomplete store rejected
- **WHEN** `Recorder.new(store: Object.new)` is called
- **THEN** `Mankai::History::ConfigurationError` is raised naming all seven missing methods

### Requirement: Atomic per-item versioning and expected_version check
`append` SHALL assign the next monotonic `version` per `(scope_key, item_type, item_id)` atomically (starting at 1), checking `expected_version` under the item lock when non-nil and returning `Success(Version)` (deeply frozen) or `Failure(:version_conflict)` without storing anything (including zero orphan head rows).

#### Scenario: Independent item sequences
- **WHEN** versions are appended for Document 1, Document 2, and Document 1 under the same tenant
- **THEN** their assigned version numbers are 1, 1, and 2

### Requirement: Memory store
`Mankai::History::Stores::Memory` SHALL implement the full store contract in process memory under one `Mutex` (never yielding under the lock), ordering `at` by `(created_at DESC, version DESC)`, preserving monotonic heads across `prune`, and leaving `@heads` unchanged on conflict, plus `recorded_versions` (frozen Array in append order) and `clear`. It does not participate in SQL transactions or rollback.

#### Scenario: Memory store clear resets state
- **WHEN** two versions are recorded on `Stores::Memory` and `clear` is called
- **THEN** `recorded_versions` is empty and the next append for the same item starts at version 1
