# jobs-sql/installation Specification

## Purpose

Defines how the SQL backend's tables are installed into an app: generated migrations that the app
owns, idempotent and upgradable.

## Requirements

### Requirement: Generated migrations
`hanami jobs install` SHALL write the migrations the app doesn't have yet into
`config/db/migrate/`: `TIMESTAMP_create_mankai_jobs_tables.rb` and
`TIMESTAMP_add_mankai_jobs_controls.rb`, recognised by those filename suffixes.

#### Scenario: Running install twice
- **WHEN** an operator runs `hanami jobs install` after both migrations exist
- **THEN** no file is written

#### Scenario: Upgrading the gem
- **WHEN** a new gem version adds a migration and the operator runs `hanami jobs install`
- **THEN** only the new migration is written

### Requirement: Table prefix
The migrations and the backend SHALL name tables with `table_prefix` (default `jobs_`), and
`install --table-prefix` SHALL generate migrations for that prefix.

#### Scenario: A custom prefix
- **WHEN** an operator runs `hanami jobs install --table-prefix=queue_`
- **THEN** the migrations create `queue_records` and the other tables with that prefix

### Requirement: Idempotent migrations
The migrations SHALL create only missing tables, columns and indexes, and their rollbacks SHALL drop
only existing ones. `install` SHALL warn about duplicate copies of a migration.

#### Scenario: Two copies of the controls migration
- **WHEN** an app has the controls migration twice and migrates
- **THEN** the second copy changes nothing

### Requirement: Working before the controls migration
Until the controls migration has run, jobs that don't use unique keys, recorded output or per-job
retention SHALL keep working.

#### Scenario: A plain job after upgrading
- **WHEN** only the create migration has run and a plain job is enqueued
- **THEN** it runs normally

### Requirement: Missing tables in development
On Hanami 3.1 or later in development, when the jobs tables are missing, the error page SHALL
explain the problem and offer to install and run the migrations.

#### Scenario: Enqueuing before migrating
- **WHEN** a developer's request enqueues a job before the tables exist
- **THEN** the error page offers to install and run the migrations
