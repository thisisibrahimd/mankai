# Spec Delta

## Purpose

Provides a SQL store for mankai-auth's accounts, passwords, identities and sessions on SQLite,
PostgreSQL, MySQL 8 or later and MariaDB, sharing the app's database and transactions.

## ADDED Requirements

### Requirement: Store options and direct construction
`Mankai::Auth::SQL.store(gateway: "db.gateway", table_prefix: "mankai_auth_")` SHALL return a
factory the provider calls at start, and `Mankai::Auth::SQL::Store.new(db:, table_prefix:)` SHALL
construct a store directly in plain Ruby without Hanami. Unknown keyword arguments SHALL raise
`ArgumentError` at the call site. Invalid `table_prefix` values (anything not matching
`/\A[a-z_][a-z0-9_]*\z/`) or invalid `gateway` types SHALL raise `Mankai::Auth::ConfigurationError`
in `prepare`/`start` (or at direct construction).

#### Scenario: An unknown option
- **WHEN** code calls `Mankai::Auth::SQL.store(tables: {})`
- **THEN** Ruby raises `ArgumentError` at the call site

#### Scenario: An invalid table prefix
- **WHEN** `table_prefix` is `"bad; DROP TABLE"`
- **THEN** it raises `Mankai::Auth::ConfigurationError`

### Requirement: Gateway forms
`gateway` SHALL accept a container key, a ROM gateway or a `Sequel::Database`. A container key
SHALL be resolved at first use, not at start. Any other value SHALL raise
`Mankai::Auth::ConfigurationError`.

#### Scenario: A separate auth database
- **WHEN** `gateway` is `"db.gateways.auth"`
- **THEN** accounts are stored in that database

### Requirement: Shared examples and Minitest contract
The SQL store SHALL pass both mankai-auth's RSpec shared store examples and Minitest store contract
on SQLite, PostgreSQL, MySQL and MariaDB in the database matrix, and SHALL include a post-`fork`
regression spec.

#### Scenario: Matrix run
- **WHEN** `make test/matrix` runs with all databases up
- **THEN** the auth-sql suite passes on each

### Requirement: Joining app transactions
When the store's gateway is the app's database, store writes inside an app transaction SHALL join
it and roll back with it.

#### Scenario: Sign-up and user row in one transaction
- **WHEN** an app transaction calls `auth.sign_up`, then fails to insert its own user row and rolls back
- **THEN** no auth account exists

### Requirement: Bound parameters only and zero Sequel.lit
Every query SHALL use Sequel's bound parameters or dataset API and SHALL NOT use `Sequel.lit`. No
input value SHALL be interpolated into SQL.

#### Scenario: Hostile email
- **WHEN** sign-up receives an email containing `'; DROP TABLE`
- **THEN** it is rejected by validation or stored literally, and no table is affected

### Requirement: Atomic counter on every database
`increment_failed_attempts` SHALL be a single `UPDATE … SET failed_attempts = failed_attempts + 1`
followed by a read in the same transaction, so that no update is lost on any database.

#### Scenario: Concurrent failures on MySQL
- **WHEN** 8 connections each fail one sign-in for the same account on MySQL
- **THEN** `failed_attempts` is 8

### Requirement: Unique constraints map to failures
Unique violations on `email`, (`provider`, `subject`) or `token_digest` SHALL be returned as
`Failure(:email_taken)`, `Failure(:identity_taken)` or retried with a new token, never raised.
Other unexpected `Sequel::DatabaseError` exceptions SHALL be wrapped in `Mankai::Auth::StoreError`
with the original exception preserved as `cause`.

#### Scenario: Racing sign-ups
- **WHEN** two connections create the same email at once
- **THEN** one succeeds and the other returns `Failure(:email_taken)`

### Requirement: Deletes without foreign-key enforcement
Deleting an account SHALL delete its passwords, identities and sessions explicitly, so SQLite
connections without `PRAGMA foreign_keys` leave no orphans.

#### Scenario: SQLite without foreign keys
- **WHEN** an account is deleted on SQLite with foreign keys off
- **THEN** none of its child rows remain

### Requirement: SQLite busy timeout advisory
On SQLite connections where `busy_handler_timeout` is unset, `SQL::Store` SHALL log one structured
advisory warning per store instance (via `logger.tagged("mankai-auth")`, never `Kernel#warn`).

#### Scenario: SQLite without busy timeout
- **WHEN** `SQL::Store` connects to SQLite with no `busy_handler_timeout` configured
- **THEN** one structured advisory warning is logged for that store instance

### Requirement: Hanami::Diagnostics integration
`mankai-auth-sql` SHALL declare `spec.metadata["hanami_diagnostics"] = "lib/mankai/auth/sql/hanami_diagnostics.rb"`
(Zeitwerk-ignored) and ship `Mankai::Auth::SQL::Diagnostics::MissingTables` matching missing
`*_accounts`, `*_passwords`, `*_identities`, and `*_sessions` errors across SQLite, PostgreSQL,
MySQL, and MariaDB, recommending `hanami auth install` and `hanami db migrate`.

#### Scenario: Missing auth table error
- **WHEN** a `Sequel::DatabaseError` indicates `mankai_auth_sessions` does not exist
- **THEN** `Diagnostics::MissingTables` matches and returns an actionable remediation hint

### Requirement: Time precision
Times SHALL round-trip with at least millisecond precision on every supported database, given
`fractional_seconds=true` on MySQL and MariaDB.

#### Scenario: MariaDB times
- **WHEN** a session is stored on MariaDB with `last_seen_at` at .123 seconds
- **THEN** it reads back with .123 seconds
