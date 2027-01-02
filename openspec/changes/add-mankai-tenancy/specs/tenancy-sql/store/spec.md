# Spec Delta

## Purpose

Defines the 4-database SQL tenant and custom-domain store (`SQLite`, `PostgreSQL`, `MySQL`,
`MariaDB`), idempotent migration generation/execution, and `Hanami::Diagnostics` integrations.

## ADDED Requirements

### Requirement: Cross-database SQL tenant store
`Mankai::Tenancy::SQL::Store` (constructed directly with `db:` or via `Mankai::Tenancy::SQL.store(gateway: "db.gateway", table_prefix: "tenancy_")`)
SHALL implement the full `Mankai::Tenancy::Store` contract on SQLite, PostgreSQL, MySQL, and
MariaDB using 100% Sequel DSL and bound parameters (zero `Sequel.lit`), normalizing all timestamps
to UTC (`.getutc`), and handling unique constraint conflicts without aborting PostgreSQL
transactions.

#### Scenario: Duplicate slug conflict preserves caller PostgreSQL transaction
- **WHEN** `sql_store.create(dup_tenant)` fails with a duplicate slug inside an open PostgreSQL
  `db.transaction`
- **THEN** it returns `Failure(:slug_taken)` without putting the outer transaction into an aborted
  state

#### Scenario: Table prefix identifier validation
- **WHEN** `table_prefix:` contains SQL metacharacters or invalid characters not matching
  `/\A[a-z_][a-z0-9_]*\z/`
- **THEN** `Mankai::Tenancy::ConfigurationError` is raised before touching the database

### Requirement: Idempotent migrations with guarded rollback
`Mankai::Tenancy::SQL::Migration` SHALL support `render(table_prefix:, migration_dsl:)`,
`install(root:, ...)`, and `apply(db, direction = :up, table_prefix: "tenancy_")` with zero `eval`.
Migrations SHALL create `<prefix>tenants` and `<prefix>domains` idempotently (`create_table?`) and
provide a guarded reversible `down` dropping `<prefix>domains` then `<prefix>tenants` (`drop_table?`).
Both `ROM::SQL` and `Sequel` DSLs SHALL be supported.

#### Scenario: Running apply twice is idempotent and down reverses cleanly
- **WHEN** `Migration.apply(db, :up)` runs twice, then `Migration.apply(db, :down)` runs
- **THEN** both `up` runs succeed without error and `down` removes both tables cleanly

### Requirement: Hanami Diagnostics for tenancy setup and runtime failures
`mankai-tenancy-sql` SHALL declare `spec.metadata["hanami_diagnostics"] = "lib/mankai/tenancy/sql/hanami_diagnostics.rb"`
(ignored by Zeitwerk) and provide diagnostics for missing tenancy tables (`MissingTables`),
PostgreSQL RLS policy violations (`RlsPolicyViolation`, SQLSTATE `42501`), and missing tenant
context (`TenantMissing`), each with accurate `applies?`, `title`, `explanation`, and `fix`.

#### Scenario: Missing table diagnostic triggers only for tenancy tables
- **WHEN** a `Sequel::DatabaseError` reports a missing `tenancy_tenants` table vs an unrelated
  `orders` table
- **THEN** `Diagnostics::MissingTables#applies?` returns `true` for `tenancy_tenants` and `false`
  for `orders`
