# Spec Delta

## Purpose

Makes any edit, deletion, insertion or reordering of stored audit events detectable, by linking each event to the previous one in its chain with a SHA-256 hash, keeping a head per chain, and providing a verification operation.

## ADDED Requirements

### Requirement: Canonical JSON
`Mankai::Audit::CanonicalJSON.generate(value)` SHALL recursively sort every Hash's keys by their String form in byte order and serialize with Ruby's `JSON.generate` and its default options (no whitespace, UTF-8, non-ASCII characters not escaped). Array order SHALL be kept.

#### Scenario: Key order does not matter
- **WHEN** canonical JSON is generated for `{"source" => "admin_panel", "reason" => "typo fix"}`
- **THEN** the result is `{"reason":"typo fix","source":"admin_panel"}`

### Requirement: Hash document
An event's hash document SHALL be the canonical JSON of a Hash with exactly these 16 keys: `action`, `actor_id`, `actor_type`, `chain_key`, `changes`, `id`, `ip_address`, `metadata`, `occurred_at`, `prev_hash`, `request_id`, `sequence`, `target_id`, `target_type`, `tenant_id`, `user_agent`. `changes` (or nil) and `metadata` SHALL be the stored canonical JSON text, embedded as Strings byte for byte (generated once, when recording), and `sequence` an Integer.

#### Scenario: Absent values
- **WHEN** an event has no target and no changes
- **THEN** its document contains `"changes":null`, `"target_id":null` and `"target_type":null`

### Requirement: Time format
`occurred_at` SHALL be written in hash documents and stored by SQL stores as `Mankai::Audit::TIME_FORMAT`, which is `%Y-%m-%dT%H:%M:%S.%6NZ` applied to the UTC time, a String of exactly 27 characters.

#### Scenario: Whole second
- **WHEN** `occurred_at` is `Time.utc(2026, 12, 17, 15, 4, 6)`
- **THEN** the formatted value is `"2026-12-17T15:04:06.000000Z"`

### Requirement: Event hash and link
`event_hash` SHALL be the lowercase hex SHA-256 of the UTF-8 hash document. `prev_hash` SHALL be the previous event's `event_hash` in the same chain, or `Mankai::Audit::ZERO_HASH` (64 `0` characters) for a chain's first event. Results SHALL match the test vectors in design.md section "Hash chain test vectors".

#### Scenario: First test vector
- **WHEN** the first test-vector event in design.md is hashed
- **THEN** its `event_hash` is `920681089c83c52d73a8c87491f8bfb8668bbde622e37aec80950f53fec37299`

#### Scenario: Second test vector
- **WHEN** the second test-vector event is hashed with that `prev_hash`
- **THEN** its `event_hash` is `1eb3b31ab1e9f9fcf5cde69572a35cb9c30c394f615751273af2109c8d7aa359`

### Requirement: Chain heads
`Recorder#chain_heads` SHALL return the store's `ChainHead` values (`chain_key`, `sequence`, `event_hash`), sorted by `chain_key` in byte order on every database, so operators can copy them to write-once storage. A head SHALL never move backwards and SHALL not change when events are purged.

#### Scenario: Listing heads
- **WHEN** chain `"acme"` has 3 events and chain `"__global__"` has 1
- **THEN** `chain_heads` returns `__global__` with sequence 1, then `acme` with sequence 3

### Requirement: Verification result
`Recorder#verify(chain_key: nil)` SHALL accept nil, a String, or an Integer (converted via `to_s`; other types SHALL raise `ArgumentError` with message `invalid chain_key: must be a String or Integer`), check every chain or only the given one, and return a `Mankai::Audit::VerificationResult` with `ok?` (true when `failures` is empty), `chains_checked`, `events_checked` and frozen `failures` (`Array<VerificationFailure>`).

#### Scenario: Untouched log
- **WHEN** verify runs on a store holding 5 events in 2 chains
- **THEN** `ok?` is true, `chains_checked` is 2, `events_checked` is 5 and `failures` is empty

#### Scenario: Unknown chain
- **WHEN** `verify(chain_key: "nope")` runs and no such chain exists
- **THEN** `ok?` is true and `chains_checked` is 0

#### Scenario: Invalid chain_key type
- **WHEN** `verify(chain_key: false)` is called
- **THEN** `ArgumentError` is raised with message `invalid chain_key: must be a String or Integer`

### Requirement: Verification checks
For each chain, verify SHALL read events by ascending sequence from the latest checkpoint (or from sequence 1 with `ZERO_HASH`) and report `:missing_event` for a sequence gap, `:broken_link` when `prev_hash` differs from the expected hash, `:hash_mismatch` when the recomputed hash differs from `event_hash`, and `:head_mismatch` when the head disagrees with the last event.

#### Scenario: Edited row
- **WHEN** an event's stored `metadata` text is changed directly in the database with triggers disabled
- **THEN** verify reports `kind: :hash_mismatch` for that event's sequence only, and `ok?` is false

#### Scenario: Deleted row
- **WHEN** sequence 3 of a 5-event chain is deleted with triggers disabled
- **THEN** verify reports exactly one failure, `kind: :missing_event` with `sequence: 3`

#### Scenario: Newest event removed
- **WHEN** the last event is deleted with triggers disabled and its head is left unchanged
- **THEN** verify reports `kind: :head_mismatch` with the head's sequence

### Requirement: Verification reads in batches
Verify SHALL read each chain through `events_after` with `limit` 1000, stopping after the first batch with fewer than 1000 events or once a batch reaches the head's sequence. When a full 1000-row batch ends exactly at `head.sequence`, verify SHALL issue one 1-row probe past `head.sequence` so a forged trailing row with a stale head is detected.

#### Scenario: Large chain
- **WHEN** verify runs on a chain of 2500 events
- **THEN** `events_after` is called 3 times for that chain, returning 1000, 1000 and 500 events

#### Scenario: Forged trailing row at exact 1000-row boundary
- **WHEN** a chain has 1000 intact events and a forged 1001st row is inserted without advancing the head
- **THEN** verify probes past sequence 1000 and reports `kind: :head_mismatch` for sequence 1001

### Requirement: Verification never re-serializes
Verify SHALL hash each chain record's stored text as it is, so changing the json gem or Ruby version can never make intact events fail verification.

#### Scenario: Float stored under an older json gem
- **WHEN** an event with metadata `{"ratio" => 1.0e20}` was stored, and verify runs under a json gem that prints that Float differently
- **THEN** verify reports no failure for it

### Requirement: Verification uses a snapshot of the heads
Verify SHALL check each chain only up to the head it read at the start, ignoring events appended while it runs, so verifying a live app reports no false failures. Purge is excluded: a purge running during verify can report `missing_event`, so the two SHALL NOT run at the same time (documented in the README).

#### Scenario: Append during verify
- **WHEN** an event is appended to a chain after verify has read the chain heads
- **THEN** verify reports no failure for that chain

