# Spec Delta

## Purpose

Defines the 4-database Sequel store for `mankai-history-sql`: shared transaction participation, per-item locking, Trilogy UTF-8 normalization, exact collations, SQLite locking warning, and lossless SQL pruning.

## ADDED Requirements

### Requirement: Store factory and borrowed database
`Mankai::History::SQL.store(gateway: "db.gateway", table_prefix: "history_", logger_key: "logger")` SHALL return a factory `->(container) { ... }` building a `Mankai::History::SQL::Store` (accepting a container key String, ROM gateway, or `Sequel::Database`, wrapping invalid/missing keys in `ConfigurationError`). `SQL::Store` MUST NOT define `#close`. Unsupported databases or invalid `table_prefix` SHALL raise `ConfigurationError`.

#### Scenario: Unsupported database rejected
- **WHEN** `Store.new(db: Sequel.mock(host: :oracle))` is called
- **THEN** `Mankai::History::ConfigurationError` is raised listing supported databases

### Requirement: SQLite busy handler warning
When given a SQLite database without `after_connect`, `Store.new` SHALL warn at most once per `Sequel::Database` (tracked via `private_constant` `ObjectSpace::WeakMap` + `Mutex`, releasing the lock before I/O) via `logger.warn` if provided, else `$stderr.write` (never `Kernel#warn`), with a message starting `[mankai-history]`. It SHALL NOT mutate the connection.

#### Scenario: Single warning per SQLite database
- **WHEN** `Store.new(db: Sequel.sqlite)` is called twice with the same database object
- **THEN** exactly one `[mankai-history]` warning is emitted

### Requirement: Shared transactions, per-item locking, and zero phantom heads
`append` SHALL use `{mode: :immediate}` on SQLite and `{isolation: :committed}` on MySQL/MariaDB (retrying `Sequel::SerializationFailure` up to 3 times only when `!db.in_transaction?`). When `expected_version > 0`, it SHALL lock the head without upserting so conflicts leave zero orphan rows. Otherwise it SHALL upsert `<prefix>item_heads` (`insert_conflict` on PG/SQLite; explicit `on_duplicate_key_update` on MySQL/MariaDB) and lock with `FOR UPDATE`.

#### Scenario: Business transaction rollback undoes version and head
- **WHEN** app code opens `db.transaction`, records a version, and raises
- **THEN** neither the version row nor the `item_heads` update persists

#### Scenario: Conflict on missing item leaves zero item_heads rows
- **WHEN** `append` is called with `expected_version: 1` on a non-existent item (standalone or inside a committed outer transaction)
- **THEN** it returns `Failure(:version_conflict)` and `<prefix>item_heads` still has 0 rows for that item

#### Scenario: Concurrent appends on one item
- **WHEN** 3 or more threads append versions to the same item concurrently on PostgreSQL, MySQL, or MariaDB
- **THEN** all appends serialize cleanly with gapless versions 1..N

### Requirement: Exact collations, indexed point-in-time reads, and Trilogy UTF-8 normalization
Tables SHALL use `collate: :C` on PostgreSQL and `utf8mb4` with `utf8mb4_0900_bin` (MySQL) or `utf8mb4_nopad_bin` (MariaDB). `at` SHALL order by `reverse(:created_at, :version)` using the item-time index. Every String read from Sequel rows SHALL be normalized to UTF-8 (converting `trilogy` `Encoding::BINARY` values) before parsing JSON, constructing `Version`s, or re-binding cursor parameters.

#### Scenario: Non-ASCII UTF-8 round trip across databases
- **WHEN** a version with `"café 日本語 🚀"` in `state`, `reason`, and `metadata` is stored and fetched
- **THEN** all returned Strings have `Encoding::UTF_8` and equal the written values on every database, regardless of `ENV["TZ"]`

### Requirement: Transaction-safe SQL prune and store contract compliance
`prune` SHALL raise `ConfigurationError` (`prune must not run inside a transaction`) if `db.in_transaction?`. Otherwise it SHALL stream `<prefix>item_heads` in `Sequel.expr` composite-keyset batches, delete eligible `<prefix>versions` rows per item via pure Sequel DSL in immediate/committed transactions, leave `<prefix>item_heads` untouched, and pass `"a mankai-history store"` on all 4 databases.

#### Scenario: Prune inside transaction rejected
- **WHEN** `prune(keep_last: 5)` is called inside `db.transaction`
- **THEN** `Mankai::History::ConfigurationError` is raised and no rows are deleted
