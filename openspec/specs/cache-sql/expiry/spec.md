# cache-sql/expiry Specification

## Purpose

Defines how the SQL store keeps its table near its limits with batched expiry passes, without an
index on times.

## Requirements

### Requirement: Read-time expiry
The store SHALL NOT delete entries when they expire. The cache SHALL treat expired entries as
misses until a pass deletes them.

#### Scenario: An expired entry
- **WHEN** an entry's `expires_in` passes
- **THEN** reads miss it, and its row remains until a pass removes it

### Requirement: Expiry passes
After every `expiry_batch_size / 2` writes, a pass SHALL examine the oldest `expiry_batch_size`
entries by row id. Over `max_entries` or `max_size`, it SHALL delete them all. Otherwise it SHALL
delete those older than `max_age` since their last write.

#### Scenario: Over max_entries
- **WHEN** the table is over `max_entries` and a pass runs
- **THEN** it deletes the whole batch it examined

#### Scenario: A long expires_in
- **WHEN** an entry has `expires_in` of 30 days and `max_age` is 14 days
- **THEN** a pass deletes it once it is older than 14 days

### Requirement: Where passes run
With `expiry: :thread`, passes SHALL run in a background thread, and errors SHALL go to `on_error`.
With `:inline`, they SHALL run in the writing thread. `cache.cleanup` SHALL run a pass at once, and
`close` SHALL wait for a running pass.

#### Scenario: Stopping the provider
- **WHEN** the provider stops during a background pass
- **THEN** `close` waits for the pass to finish

### Requirement: Size estimates
The store SHALL estimate the entry count from the gap between the highest and lowest row id, and
the size from that count and the average size of the newest 1,000 entries.

#### Scenario: A large table
- **WHEN** a pass checks `max_size` on a table with millions of rows
- **THEN** it uses the estimate, not a full count
