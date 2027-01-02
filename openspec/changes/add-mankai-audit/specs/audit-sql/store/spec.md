# Spec Delta

## Purpose

Defines the SQL store of mankai-audit-sql: how it connects through the app's Sequel database, joins the app's transactions, serializes appends per chain, stores values portably, and purges safely on PostgreSQL, MySQL, MariaDB and SQLite.

## ADDED Requirements

### Requirement: Store factory
`Mankai::Audit::SQL.store(gateway: "db.gateway", table_prefix: "audit_", logger_key: "logger")` SHALL return a factory `->(container) { ... }` that builds a `Mankai::Audit::SQL::Store` (which MUST NOT define `#close` since it borrows the app's DB). `gateway` SHALL accept a container key, a ROM gateway (its `connection` is used) or a `Sequel::Database`; anything else SHALL raise `ConfigurationError` starting `gateway must be`.

#### Scenario: Provider with the SQL store
- **WHEN** the provider sets `config.store = Mankai::Audit::SQL.store` in a Hanami app with a default database
- **THEN** `Hanami.app["audit.store"]` is a `Mankai::Audit::SQL::Store` using the `"db.gateway"` connection

### Requirement: Supported databases
`Store.new(db:, table_prefix: "audit_", logger: nil)` SHALL accept a `Sequel::Database` whose `database_type` is `:postgres`, `:mysql` (MySQL 8+ and MariaDB) or `:sqlite`, and raise `ConfigurationError` with message `unsupported database <type>; supported: postgres, mysql, sqlite` for any other.

#### Scenario: Unsupported database
- **WHEN** the store is built with `Sequel.mock(host: :oracle)`
- **THEN** `Mankai::Audit::ConfigurationError` is raised with message `unsupported database oracle; supported: postgres, mysql, sqlite`

### Requirement: Table prefix
`table_prefix` SHALL match `\A[a-z][a-z0-9_]{0,29}\z`; the store SHALL use tables `<prefix>events`, `<prefix>chain_heads` and `<prefix>checkpoints`. Another value SHALL raise `ConfigurationError` starting `table_prefix must`.

#### Scenario: Custom prefix
- **WHEN** the store is built with `table_prefix: "compliance_"`
- **THEN** it reads and writes `compliance_events`, `compliance_chain_heads` and `compliance_checkpoints`

### Requirement: SQLite busy handler warning
When the database is SQLite and has no `after_connect` option, `Store.new` SHALL warn at most once per database object via `logger.warn` (when `logger` is provided) or `$stderr.write` (never `Kernel#warn`), with a message starting `[mankai-audit]` explaining how to add a busy handler. It SHALL not change the connection.

#### Scenario: SQLite without a busy handler
- **WHEN** `Store.new(db: Sequel.sqlite)` is called twice with the same database and no `after_connect`
- **THEN** one warning starting `[mankai-audit]` is written to standard error (or `logger.warn` when a logger is given)

### Requirement: Shared transactions
`append` SHALL run inside `db.transaction`, so when the caller already has a transaction open on the same connection, the event and chain-head change commit or roll back with the caller's work.

#### Scenario: Business write rolls back
- **WHEN** app code opens `db.transaction`, updates a user, records an event, then raises
- **THEN** neither the user update nor the event is stored, and the chain head is unchanged

#### Scenario: Business write commits
- **WHEN** the same transaction completes
- **THEN** both the user update and the event are stored

### Requirement: Appends serialize per chain
`append` SHALL create the chain's head row if missing (sequence 0, `ZERO_HASH`) and lock it before computing the next sequence: with `SELECT ... FOR UPDATE` on PostgreSQL and MySQL (using explicit `on_duplicate_key_update(chain_key: Sequel[:chain_key])`), and through SQLite's database write lock. Appends to different chains SHALL not wait on each other on PostgreSQL and MySQL.

#### Scenario: Concurrent appends on one chain
- **WHEN** two connections append to chain `"acme"` at the same time on PostgreSQL, MySQL or MariaDB
- **THEN** one waits for the other, and the two events get consecutive sequences with valid links

### Requirement: Portable stored values
Every time SHALL be stored as its `TIME_FORMAT` String and read back with `Time.iso8601(...).getutc`; `changes` and `metadata` SHALL be stored as their canonical JSON text. Every String read from Sequel rows SHALL be normalized to UTF-8 (handling drivers such as `trilogy` returning `Encoding::BINARY` for binary collations). Reading an event SHALL return values equal to `append`, and `verify` SHALL pass for non-ASCII UTF-8 payloads.

#### Scenario: Round trip with non-ASCII UTF-8
- **WHEN** an event with non-ASCII UTF-8 text (e.g. `"café 日本語 🚀"`) is appended, read back with `query`, and verified
- **THEN** `read.to_h == appended.to_h` with UTF-8 strings and `verify.ok?` is true on every supported database, whatever the process time zone

### Requirement: Case-sensitive matching on MySQL
On MySQL and MariaDB, the three tables SHALL use charset `utf8mb4`, and every String column SHALL use a binary NO PAD collation: `utf8mb4_0900_bin` on MySQL and `utf8mb4_nopad_bin` on MariaDB (chosen with `mariadb?`), so filters and keyset comparisons match the other databases exactly, including trailing spaces.

#### Scenario: Trailing spaces on MySQL
- **WHEN** events with `actor_id` `"42"` and `"42 "` exist on MySQL or MariaDB and the query uses `actor_id: "42"`
- **THEN** only the first event is returned

#### Scenario: Case on MySQL
- **WHEN** events with `actor_type` `"User"` and `"user"` exist on MySQL and the query uses `actor_type: "User"`
- **THEN** only the `"User"` events are returned

### Requirement: Purge safety
`purge(before:, now:)` SHALL raise `ConfigurationError` with message `purge must not run inside a transaction` when the connection is in a transaction. Otherwise it SHALL purge each chain in its own transaction, enabling deletes only for that transaction, inserting the checkpoint atomically, and accumulating `deleted_count` from deleted rows. Concurrent purge runs are unsupported and documented in the README.

#### Scenario: Purge inside a transaction
- **WHEN** `purge` is called inside `db.transaction`
- **THEN** `Mankai::Audit::ConfigurationError` is raised and nothing is deleted

#### Scenario: Deletes stay blocked after purge
- **WHEN** purge finishes on MySQL and the same connection then runs `DELETE FROM audit_events`
- **THEN** the database rejects the delete

### Requirement: Shared store examples pass
The SQL store SHALL pass `it_behaves_like "a mankai-audit store"` on SQLite, and on PostgreSQL, MySQL and MariaDB in the database matrix.

#### Scenario: Matrix run
- **WHEN** `make test/matrix` runs with every database started
- **THEN** the mankai-audit-sql suite passes on each

