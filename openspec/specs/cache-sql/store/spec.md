# cache-sql/store Specification

## Purpose

Provides a SQL table store for mankai-cache, so every process and server using the database shares
the same entries, on PostgreSQL, MySQL 8 or later, MariaDB and SQLite.

## Requirements

### Requirement: Store options and defaults
`Mankai::Cache::SQL.store` SHALL accept `gateway` (`"db.gateway"`), `table` (`:cache_entries`),
`max_age` (two weeks), `max_entries` and `max_size` (`nil`), `expiry_batch_size` (100), `expiry`
(`:thread`), `clock` and `on_error`.

#### Scenario: An unknown option
- **WHEN** the provider starts with `Mankai::Cache::SQL.store(ttl: 5)`
- **THEN** it raises `ArgumentError`

#### Scenario: An invalid expiry mode
- **WHEN** `expiry` is `:cron`
- **THEN** it raises `Mankai::Cache::ConfigurationError`

### Requirement: Gateway forms
`gateway` SHALL accept a container key, a ROM gateway or a `Sequel::Database`.

#### Scenario: A separate cache database
- **WHEN** `gateway` is `"db.gateways.cache"`
- **THEN** entries are stored in that database

### Requirement: Hashed key lookups
Each row SHALL have a `key_hash`, the first 8 bytes of the key's SHA-256 digest, with a unique
index. Lookups SHALL use it, and reads SHALL compare the full key.

#### Scenario: A very long key
- **WHEN** an entry is written under a 250-byte key
- **THEN** it is found through its 8-byte hash

### Requirement: Upsert writes
Each write SHALL be one upsert for one or many entries: `ON CONFLICT` on PostgreSQL and SQLite,
`ON DUPLICATE KEY` on MySQL and MariaDB.

#### Scenario: Overwriting an entry
- **WHEN** a key is written twice
- **THEN** one row remains, with the second value

### Requirement: Atomic increments across servers
`increment` SHALL lock the row with `FOR UPDATE`, or an immediate transaction on SQLite. If another
process inserts the row first, it SHALL retry on that row.

#### Scenario: Two servers incrementing
- **WHEN** two servers increment a missing counter at once
- **THEN** the counter ends at 2

### Requirement: Clearing
`clear` SHALL delete every row in the table.

#### Scenario: Clearing between tests
- **WHEN** a spec calls `cache.clear`
- **THEN** the table is empty

### Requirement: SQLite busy handler warning
On SQLite, the store SHALL NOT change connection settings, and SHALL print a warning to standard
error when the connection has no `after_connect` option.

#### Scenario: Creating the store without a handler
- **WHEN** the store is created on SQLite without `after_connect`
- **THEN** a warning is printed to standard error
