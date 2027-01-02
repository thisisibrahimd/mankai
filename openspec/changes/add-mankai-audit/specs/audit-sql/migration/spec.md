# Spec Delta

## Purpose

Defines the app-owned migration of mankai-audit-sql: the three tables and their indexes, the triggers that keep audit rows append-only on each database, and the installer behind `hanami audit install --backend=sql`.

## ADDED Requirements

### Requirement: Migration template
`Mankai::Audit::SQL::Migration.render(table_prefix: "audit_", migration_dsl: "ROM::SQL")` SHALL validate `table_prefix` and `migration_dsl` (`"ROM::SQL"` or `"Sequel"`, else `ConfigurationError`), returning Ruby source for the tables, indexes, and triggers in design.md. `Migration.apply(db, direction = :up, table_prefix: "audit_")` SHALL run pure-Ruby Sequel DDL and triggers with zero `eval`.

#### Scenario: Applied on each database
- **WHEN** `Migration.apply(db)` runs on an empty PostgreSQL, MySQL, MariaDB or SQLite database
- **THEN** the three tables, their indexes and the triggers exist

#### Scenario: Invalid migration_dsl rejected
- **WHEN** `Migration.render(migration_dsl: "Kernel.system('id')")` is called
- **THEN** `Mankai::Audit::ConfigurationError` is raised

### Requirement: Idempotent up, refusing down
Running the migration twice SHALL succeed and leave one copy of each table and trigger. Rolling it back SHALL raise `Sequel::Error` with message `mankai-audit-sql refuses to drop audit tables; drop them by hand if you mean to destroy the audit log`.

#### Scenario: Applied twice
- **WHEN** `Migration.apply(db)` runs twice on the same database
- **THEN** the second run succeeds and changes nothing

#### Scenario: Rollback
- **WHEN** `Migration.apply(db, :down)` runs
- **THEN** `Sequel::Error` is raised and the tables remain

### Requirement: Updates are rejected
The database SHALL reject every `UPDATE` on `<prefix>events` and `<prefix>checkpoints`, from any role or client, with a message containing `UPDATE on <table> is not allowed (append-only table)`.

#### Scenario: Update on PostgreSQL
- **WHEN** `audit_events` holds an event and any session runs `UPDATE audit_events SET action = 'x.y'`
- **THEN** a `Sequel::DatabaseError` is raised whose SQLSTATE is `42501`, and no row changes

#### Scenario: Update on MySQL
- **WHEN** any session runs that update on MySQL or MariaDB
- **THEN** a `Sequel::DatabaseError` is raised whose driver error code is 1644 (from `SIGNAL SQLSTATE '45000'`)

### Requirement: Deletes are rejected outside purge
The database SHALL reject `DELETE` on `<prefix>events` unless deletes were enabled by the store's purge for the current transaction, and SHALL reject every `DELETE` on `<prefix>checkpoints` and `<prefix>chain_heads`.

#### Scenario: Ad-hoc delete
- **WHEN** `audit_events` holds an event and a session runs `DELETE FROM audit_events` without purge
- **THEN** the database rejects it with a message containing `DELETE on audit_events is not allowed`

#### Scenario: Deleting a chain head
- **WHEN** an event has been recorded and any session runs `DELETE FROM audit_chain_heads`
- **THEN** the database rejects it, so no chain can be hidden from verification

### Requirement: Truncate is rejected on PostgreSQL
On PostgreSQL the database SHALL reject `TRUNCATE` of all three tables. On MySQL and MariaDB, where triggers cannot stop `TRUNCATE`, the README SHALL say that the app's user must not hold the `DROP` privilege on them.

#### Scenario: Truncate on PostgreSQL
- **WHEN** a session runs `TRUNCATE audit_events`
- **THEN** a `Sequel::DatabaseError` with SQLSTATE `42501` is raised and the rows remain

### Requirement: Installer
`Migration.install(root:, out:, table_prefix: "audit_", gateway: nil, now: Time.now.utc)` SHALL validate `table_prefix` and non-nil `gateway` (`/\A[a-z_][a-z0-9_]*\z/`, else `ConfigurationError`), write `config/db/migrate/<now>_create_mankai_audit_tables.rb` (or `config/db/<gateway>_migrate/`), print `Created <path>` and migrate instructions, and return the path. If one exists, it SHALL print `Migration already exists: <path>` and write nothing.

#### Scenario: Fresh install
- **WHEN** `hanami audit install` runs in an app with mankai-audit-sql in the `:cli` group
- **THEN** the migration file is created and its path printed

#### Scenario: Second install
- **WHEN** the command runs again
- **THEN** it prints `Migration already exists: <path>` and creates no file

#### Scenario: Invalid gateway rejected
- **WHEN** `Migration.install(root:, out:, gateway: "../escape")` is called
- **THEN** `Mankai::Audit::ConfigurationError` is raised and no file is written

### Requirement: Missing tables diagnostics
`mankai-audit-sql` SHALL provide `Mankai::Audit::SQL::Diagnostics` and optional `Hanami::Diagnostics` registration (`hanami_diagnostics.rb`) that recognizes missing `<prefix>events`, `<prefix>chain_heads`, and `<prefix>checkpoints` errors on SQLite, PostgreSQL, MySQL, and MariaDB and suggests running `bundle exec hanami audit install` and `bundle exec hanami db migrate`.

#### Scenario: Missing audit table diagnostic
- **WHEN** a `Sequel::DatabaseError` reports that `audit_events` does not exist
- **THEN** `Mankai::Audit::SQL::Diagnostics` matches it and includes `hanami audit install` and `hanami db migrate` in its hint

### Requirement: Least-privilege guidance
The mankai-audit-sql README SHALL give, for PostgreSQL and for MySQL, the statements in design.md section "Database roles" that let the app's role only insert and read audit rows, and a maintainer role run purge.

#### Scenario: README contains grants
- **WHEN** a reader opens the README's "Harden the database" section
- **THEN** it contains the exact statements from design.md for both databases

