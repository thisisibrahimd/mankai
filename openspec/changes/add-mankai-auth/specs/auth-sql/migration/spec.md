# Spec Delta

## Purpose

Defines how the four mankai-auth tables are rendered, installed into a Hanami app and applied to a
plain Sequel database.

## ADDED Requirements

### Requirement: Installing the migration
`Mankai::Auth::SQL::Migration.install(root:, table_prefix:, gateway:)` SHALL write
`<timestamp>_create_<table_prefix>tables.rb`, for example `create_mankai_auth_tables`. It SHALL go
into `config/db/migrate`, or `config/db/<gateway>_migrate` for another gateway. It SHALL write
nothing if a migration with that name exists, and SHALL return the path.

#### Scenario: Installing twice
- **WHEN** `install` runs after the migration exists
- **THEN** it prints `Migration already exists` and writes nothing

#### Scenario: A second prefix
- **WHEN** `install` runs with `table_prefix: "admin_auth_"` after the default migration exists
- **THEN** it writes `<timestamp>_create_admin_auth_tables.rb`

### Requirement: Tables and columns
The migration SHALL create `accounts`, `passwords`, `identities` and `sessions` tables with the
prefix. It SHALL use the columns, types, sizes, defaults and nullability listed in design.md.

#### Scenario: Inspecting the schema
- **WHEN** the migration is applied on PostgreSQL
- **THEN** `mankai_auth_sessions.token_digest` is a non-null 64-character string with a unique index

### Requirement: Indexes and keys
The migration SHALL create these:

- a unique index on `accounts.email`;
- a unique index on `identities (provider, subject)`;
- a unique index on `sessions.token_digest`;
- indexes on `identities.account_id`, `sessions (account_id, revoked_at)`, `sessions.expires_at`
  and `sessions.revoked_at`;
- cascading foreign keys from every child table to `accounts.id`.

#### Scenario: Cleanup query plan
- **WHEN** `delete_ended_sessions` deletes by `revoked_at` and `expires_at`
- **THEN** the query can use those indexes

### Requirement: Idempotent migration
The migration SHALL use `create_table?`, so existing tables are left alone. Rolling back SHALL drop
the four tables, children first.

#### Scenario: Rolling back
- **WHEN** the migration is rolled back
- **THEN** all four tables are dropped without foreign-key errors

### Requirement: Fractional seconds on MySQL
On MySQL and MariaDB connected with `fractional_seconds=true`, time columns SHALL be created with
microsecond precision.

#### Scenario: MySQL time columns
- **WHEN** the migration is applied on MySQL with `fractional_seconds=true`
- **THEN** `sessions.last_seen_at` is `datetime(6)`

### Requirement: Rendering and applying
`Migration.render(table_prefix:, migration_dsl:)` SHALL validate `table_prefix` against
`/\A[a-z_][a-z0-9_]*\z/` and `migration_dsl` against `%w[ROM::SQL Sequel]` (raising
`Mankai::Auth::ConfigurationError` otherwise) before rendering, and SHALL include a header comment
marking the generated migration as app-owned and editable. `Migration.apply(db, direction = :up,
table_prefix: "mankai_auth_")` SHALL build and apply `Sequel.migration` directly in Ruby (never
using `eval`).

#### Scenario: Testing outside Hanami
- **WHEN** a test calls `Migration.apply(Sequel.sqlite)`
- **THEN** the four tables exist, and a store on that database passes the shared examples

#### Scenario: Invalid table prefix or DSL
- **WHEN** `Migration.render(table_prefix: "bad-prefix", migration_dsl: "Eval")` is called
- **THEN** it raises `Mankai::Auth::ConfigurationError` before rendering ERB

### Requirement: CLI installer hook
Loading mankai-auth-sql when mankai-auth's CLI is loaded (checked with an exact `LoadError#path`
guard) SHALL register an `sql` installer that `hanami auth install` calls.

#### Scenario: Installing through the CLI
- **WHEN** `hanami auth install --backend sql` runs with both gems in the `:cli` group
- **THEN** the migration file is created
