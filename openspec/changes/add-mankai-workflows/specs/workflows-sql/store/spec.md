# Spec Delta

## Purpose

Stores workflow runs, histories, activities and timers durably in the same SQL database and
transaction as mankai-jobs-sql, on PostgreSQL, MySQL, MariaDB and SQLite.

## ADDED Requirements

### Requirement: Supported databases
The SQL store SHALL support the same databases and versions as mankai-jobs-sql, and SHALL pass the
shared store examples on each.

#### Scenario: Running the matrix
- **WHEN** `make test/matrix` runs against the started databases
- **THEN** the mankai-workflows-sql suite passes on SQLite, PostgreSQL, MySQL and MariaDB

### Requirement: Installable migration
`hanami workflows install` SHALL write one migration that creates every workflow table, with a
configurable table prefix (default `workflow_`), next to the jobs migration.

#### Scenario: Installing with a prefix
- **WHEN** an operator installs with prefix `wf_`
- **THEN** the migration creates tables named `wf_runs`, `wf_open_runs`, `wf_events`,
  `wf_activities` and `wf_timers`

### Requirement: Id columns fit prefixed ULIDs
Columns holding engine-generated ids SHALL be sized from the id types. Workflow id columns SHALL
hold 255 characters.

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

### Requirement: Concurrent workers
Locking SHALL make two workers that process tasks, signals, activity results and timers for the
same run apply their changes one after another, with no lost or duplicated event.

#### Scenario: A signal racing a timer
- **WHEN** a signal and a timer for the same run are recorded at the same moment by two processes
- **THEN** the history contains both events, with consecutive positions
