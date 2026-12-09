# Spec Delta

## Purpose

Provides a SQL store for mankai-auth's accounts, passwords, identities and sessions on SQLite,
PostgreSQL, MySQL 8 or later and MariaDB, sharing the app's database and transactions.

## ADDED Requirements

### Requirement: Store options
`Mankai::Auth::SQL.store` SHALL accept `gateway` (`"db.gateway"`) and `table_prefix`
(`"mankai_auth_"`), and return a factory the provider calls at start. Unknown options SHALL raise
`ArgumentError`.

#### Scenario: An unknown option
- **WHEN** the provider starts with `Mankai::Auth::SQL.store(tables: {})`
- **THEN** it raises `ArgumentError`

### Requirement: Gateway forms
`gateway` SHALL accept a container key, a ROM gateway or a `Sequel::Database`. A container key
SHALL be resolved at first use, not at start.

#### Scenario: A separate auth database
- **WHEN** `gateway` is `"db.gateways.auth"`
- **THEN** accounts are stored in that database

### Requirement: Shared examples
The SQL store SHALL pass mankai-auth's shared store examples on SQLite, PostgreSQL, MySQL and
MariaDB in the database matrix.

#### Scenario: Matrix run
- **WHEN** `make test/matrix` runs with all databases up
- **THEN** the auth-sql suite passes on each

### Requirement: Joining app transactions
When the store's gateway is the app's database, store writes inside an app transaction SHALL join
it and roll back with it.

#### Scenario: Sign-up and user row in one transaction
- **WHEN** an app transaction calls `auth.sign_up`, then fails to insert its own user row and rolls back
- **THEN** no auth account exists

### Requirement: Bound parameters only
Every query SHALL use Sequel's bound parameters or dataset API. No input value SHALL be
interpolated into SQL.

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

#### Scenario: Racing sign-ups
- **WHEN** two connections create the same email at once
- **THEN** one succeeds and the other returns `Failure(:email_taken)`

### Requirement: Deletes without foreign-key enforcement
Deleting an account SHALL delete its passwords, identities and sessions explicitly, so SQLite
connections without `PRAGMA foreign_keys` leave no orphans.

#### Scenario: SQLite without foreign keys
- **WHEN** an account is deleted on SQLite with foreign keys off
- **THEN** none of its child rows remain

### Requirement: Time precision
Times SHALL round-trip with at least millisecond precision on every supported database, given
`fractional_seconds=true` on MySQL and MariaDB.

#### Scenario: MariaDB times
- **WHEN** a session is stored on MariaDB with `last_seen_at` at .123 seconds
- **THEN** it reads back with .123 seconds
