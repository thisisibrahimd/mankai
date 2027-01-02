# Spec Delta

## Purpose

Defines the contract every audit store fulfils, how events are grouped into per-tenant chains with gapless sequences, and the built-in thread-safe memory store used in tests and development.

## ADDED Requirements

### Requirement: Store contract
A store SHALL implement `append(event, changes_json:, metadata_json:)`, `query(filters:, order:, limit:, after:)`, `chain_heads`, `latest_checkpoint(chain_key)`, `events_after(chain_key:, sequence:, limit:)` and `purge(before:, now:)` with the behavior defined in this change. `Recorder.new` SHALL check that the store responds to all six.

#### Scenario: Custom store accepted
- **WHEN** `Recorder.new` is given an object implementing all six methods
- **THEN** no error is raised

#### Scenario: Incomplete store rejected
- **WHEN** `Recorder.new` is given an object that lacks `purge`
- **THEN** `Mankai::Audit::ConfigurationError` is raised with message `store must respond to purge`

### Requirement: Append assigns chain fields
`append(event, changes_json:, metadata_json:)` SHALL receive an event whose chain fields are nil, plus the canonical JSON texts computed by the recorder, store the texts unchanged, and return a new frozen event with `chain_key`, `sequence`, `prev_hash` and `event_hash` set.

#### Scenario: Appended event
- **WHEN** an event is appended to a new chain
- **THEN** the returned event has `sequence` 1 and `prev_hash` of 64 `0` characters

### Requirement: Chain key assignment
Each event SHALL belong to exactly one chain: `chain_key` SHALL equal `tenant_id` when present and `"__global__"` when `tenant_id` is nil.

#### Scenario: Tenant chain
- **WHEN** an event is recorded with `tenant_id` `"acme"`
- **THEN** its `chain_key` is `"acme"`

#### Scenario: Global chain
- **WHEN** an event is recorded without a tenant
- **THEN** its `chain_key` is `"__global__"`

### Requirement: Gapless sequences per chain
Within a chain, `sequence` SHALL start at 1 and increase by exactly 1 per appended event, with no gaps or duplicates under concurrent appends. Chains SHALL be numbered independently.

#### Scenario: Two chains
- **WHEN** events are recorded for tenants `"a"`, `"b"`, `"a"` in that order on an empty store
- **THEN** their sequences are 1, 1 and 2

### Requirement: Query primitive
`query(filters:, order:, limit:, after:)` SHALL return an Array of at most `limit` events matching every entry of `filters` (keys as in audit/querying), ordered by `occurred_at` then `id` in `order` (`:desc` or `:asc`), starting strictly after the position `after` (nil, or a `Cursor` with `occurred_at` and `id`).

#### Scenario: Position after a cursor
- **WHEN** events E1, E2 and E3 exist in time order and `query(filters: {}, order: :asc, limit: 10, after: Cursor.for(E1))` is called
- **THEN** it returns E2 and E3

### Requirement: Chain read primitives
`chain_heads` SHALL return one `ChainHead` per chain, sorted by `chain_key` byte order. `latest_checkpoint(chain_key)` SHALL return the `Checkpoint` with the highest `purged_through_sequence` for that chain, or nil. `events_after(chain_key:, sequence:, limit:)` SHALL return up to `limit` `ChainRecord` values of that chain with a greater sequence, sorted ascending by `sequence`.

#### Scenario: Reading a chain in batches
- **WHEN** chain `"acme"` has sequences 1 to 5 and `events_after(chain_key: "acme", sequence: 2, limit: 2)` is called
- **THEN** it returns the chain records with sequences 3 and 4

### Requirement: Memory store
`Mankai::Audit::Stores::Memory` SHALL implement the store contract in process memory, guarded by one `Mutex` (never yielding under the lock), with the same hashing, chain, sorting, and purge rules as SQL, plus `events` (frozen Array in append order) and `clear`. It is in-process only and does not participate in SQL transactions or rollback.

#### Scenario: Memory store clear
- **WHEN** three events are appended and `clear` is called
- **THEN** `events` is empty and `chain_heads` is empty

### Requirement: Chain records keep the hashed text
A `Mankai::Audit::ChainRecord` SHALL hold an event's 16 hash-document fields exactly as stored, with `changes` and `metadata` as their canonical JSON text (not parsed), plus `event_hash`, so verification can rehash what is stored without parsing or re-serializing it.

#### Scenario: Unparsable stored metadata
- **WHEN** a row's stored metadata text is changed to `{` with triggers disabled
- **THEN** `events_after` still returns that row's chain record, and verify reports `:hash_mismatch` for it

