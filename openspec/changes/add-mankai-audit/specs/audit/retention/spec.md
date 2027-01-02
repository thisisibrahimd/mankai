# Spec Delta

## Purpose

Lets operators delete audit events older than a configured retention period while the remaining chain still verifies, and keeps a permanent record of every purge.

## ADDED Requirements

### Requirement: Retention setting
`retention_period` SHALL be nil (keep forever, the default) or a positive Integer number of seconds. Any other value SHALL raise `ConfigurationError` when the recorder is built.

#### Scenario: Invalid retention
- **WHEN** a recorder is built with `retention_period: -5`
- **THEN** `Mankai::Audit::ConfigurationError` is raised with a message starting `retention_period must be`

### Requirement: Purge guards
`Recorder#purge(before:)` SHALL raise `ConfigurationError` with message `retention_period is not set` when it is nil, and `RetentionError` when `before` is later than the clock's time minus `retention_period`, deleting nothing in both cases. Otherwise it SHALL call the store's `purge(before:, now:)` with `before` and the clock's time in UTC, truncated to whole microseconds; stores do not check retention.

#### Scenario: Retention disabled
- **WHEN** `retention_period` is nil and `purge(before: Time.now)` is called
- **THEN** `Mankai::Audit::ConfigurationError` is raised

#### Scenario: Purging recent data
- **WHEN** `retention_period` is 90 days and `before` is 30 days ago
- **THEN** `Mankai::Audit::RetentionError` is raised and the store is unchanged

### Requirement: Purge removes an oldest prefix per chain
For each chain, purge SHALL find the highest `sequence` whose event has `occurred_at` earlier than `before`, and delete every event of that chain with `sequence` at or below it, so each chain loses only a contiguous oldest prefix.

#### Scenario: Partial purge
- **WHEN** a chain has events 1 to 10 and events 1 to 4 occurred before `before`
- **THEN** events 1 to 4 are deleted and 5 to 10 remain

### Requirement: Checkpoint written with the delete
For each chain it purges, purge SHALL store one `Checkpoint` with `chain_key`, `purged_through_sequence`, `last_event_hash` (the hash of the event at that sequence), `purged_count`, `before_time` (`before`) and `created_at` (`now`), atomically with the deletion.

#### Scenario: Checkpoint content
- **WHEN** events 1 to 4 of chain `"acme"` are purged
- **THEN** `latest_checkpoint("acme")` has `purged_through_sequence` 4 and `last_event_hash` equal to event 4's former `event_hash`

### Requirement: Verification after purge
After a purge, verify SHALL start each chain from its latest checkpoint and report the chain valid when the remaining events are intact.

#### Scenario: Verify after purge
- **WHEN** events 1 to 4 of a 10-event chain are purged and verify runs
- **THEN** `ok?` is true and `events_checked` is 6

### Requirement: Appends continue after purge
Purging SHALL NOT change any chain head, so later events continue the sequence.

#### Scenario: Append after a full purge
- **WHEN** all 10 events of a chain are purged and a new event is recorded in it
- **THEN** the new event has sequence 11 and `prev_hash` equal to event 10's former hash, and verify succeeds

### Requirement: Purge result
`purge` SHALL return a `Mankai::Audit::PurgeResult` with `deleted_count` (events removed in total) and `checkpoints` (the checkpoints created, sorted by `chain_key`).

#### Scenario: Nothing old enough
- **WHEN** no event is older than `before`
- **THEN** `deleted_count` is 0 and `checkpoints` is empty

