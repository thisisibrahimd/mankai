# workflows-sql/store Specification

## Purpose

Stores workflow runs, histories, activities and timers durably in the same SQL database and
transaction as mankai-jobs-sql, on PostgreSQL, MySQL, MariaDB and SQLite.

## Requirements

### Requirement: Supported databases
The SQL store SHALL support the same databases and versions as mankai-jobs-sql, and SHALL pass the
shared store examples on each.

#### Scenario: Running the matrix
- **WHEN** `make test/matrix` runs against the started databases
- **THEN** the mankai-workflows-sql suite passes on SQLite, PostgreSQL, MySQL and MariaDB

### Requirement: Installable migration & identifier validation
`hanami workflows install` SHALL write one editable, idempotent (`create_table?`) migration for
every workflow table with a configurable `table_prefix` (default `workflow_`). Both `table_prefix`
(`/\A[a-z_][a-z0-9_]*\z/` in valid UTF-8/ASCII) and `migration_dsl` (`%w[ROM::SQL Sequel]`) SHALL
be validated before rendering or store construction, raising `Mankai::Workflows::ConfigurationError`.

#### Scenario: Installing with a prefix
- **WHEN** an operator installs with prefix `wf_`
- **THEN** the migration creates tables named `wf_runs`, `wf_open_runs`, `wf_events`,
  `wf_activities` and `wf_timers`

#### Scenario: Rejecting an unsafe or invalid-encoding table prefix
- **WHEN** a caller configures `table_prefix: "wf_; DROP TABLE users"` or invalid UTF-8/UTF-16 bytes
- **THEN** initialization and migration rendering raise `Mankai::Workflows::ConfigurationError`

### Requirement: SQL query safety & UTC timestamps
`Migration.apply(db)` SHALL build its Sequel migration directly in Ruby without `eval`, and all
store queries SHALL use Sequel's DSL with zero `Sequel.lit`. All timestamps written or compared in
SQL (`started_at`, `closed_at`, `updated_at`, `recorded_at`, `fire_at`, `execution_deadline`) SHALL
be normalized to UTC (`.getutc`) so non-UTC host timezones with `Sequel.database_timezone = nil`
never drift.

#### Scenario: Non-UTC host timezone with default Sequel timezone
- **WHEN** the SQL store writes and queries runs or timers with `TZ=America/New_York` and
  `Sequel.database_timezone = nil`
- **THEN** stored timestamps and deadline comparisons remain accurate in UTC

### Requirement: Id columns fit prefixed ULIDs
Columns holding engine-generated ids SHALL be sized from the id types. Workflow id columns SHALL
hold 255 characters (and `Client` entry points SHALL validate `workflow_id` length before querying
SQL).

#### Scenario: A long custom delimiter
- **WHEN** the id delimiter is set to 8 characters
- **THEN** run ids (3 + 8 + 26 = 37 characters) are stored and read back unchanged

### Requirement: Open-run uniqueness without partial indexes
The store SHALL enforce one open run per workflow id on every database, without partial unique
indexes, and conflicting inserts SHALL NOT abort the caller's transaction.

#### Scenario: Concurrent starts on PostgreSQL
- **WHEN** two transactions start `order-7` at the same moment
- **THEN** exactly one creates a run
- **AND** the other gets `Failure[:already_started, run_id]`, and its transaction stays usable

### Requirement: Concurrent workers & fork safety
Locking SHALL make two workers that process tasks, signals, activity results and timers for the
same run apply their changes one after another, with no lost or duplicated event. Forking an
already-constructed store/provider (matching `hanami jobs start` default `mode: :fork`) SHALL work
cleanly in child processes without sharing stale connections or locks.

#### Scenario: A signal racing a timer
- **WHEN** a signal and a timer for the same run are recorded at the same moment by two processes
- **THEN** the history contains both events, with consecutive positions

### Requirement: Hanami::Diagnostics for missing tables
`mankai-workflows-sql` SHALL declare `spec.metadata["hanami_diagnostics"] = "lib/mankai/workflows/sql/hanami_diagnostics.rb"`,
ignore `hanami_diagnostics.rb` in Zeitwerk, and register `Mankai::Workflows::SQL::Diagnostics::MissingTables`
for `Sequel::DatabaseError` matching missing workflow tables across SQLite, PostgreSQL, MySQL, and
MariaDB with actionable fix instructions (`hanami workflows install` + `hanami db migrate`).

#### Scenario: Missing workflow tables in development
- **WHEN** a query raises `Sequel::DatabaseError` for a missing `workflow_runs` table
- **THEN** `MissingTables#applies?` is true and `#fix` advises running `hanami workflows install` and `hanami db migrate`
