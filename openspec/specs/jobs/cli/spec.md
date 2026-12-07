# jobs/cli Specification

## Purpose

Provides `hanami jobs` commands to run the jobs processes, install backend files and clear finished
jobs.

## Requirements

### Requirement: Commands available from the cli group
The `hanami jobs` commands SHALL be available when mankai-jobs is in the Gemfile's `:cli` group.

#### Scenario: Listing commands
- **WHEN** mankai-jobs is in the `:cli` group and an operator runs `hanami jobs`
- **THEN** `start`, `install` and `clear` are listed

### Requirement: Starting the jobs processes
`hanami jobs start` SHALL run the backend's processes until TERM or INT (graceful) or QUIT
(immediate). It SHALL accept `--mode=fork|async` (default `fork`), `--only=KINDS` (worker,
dispatcher, scheduler), `--prepare`, and `--provider` (default `queue`).

#### Scenario: Only workers
- **WHEN** an operator runs `hanami jobs start --only=worker`
- **THEN** no dispatcher or scheduler runs in that command

#### Scenario: Preparing instead of booting
- **WHEN** an operator runs `hanami jobs start --prepare`
- **THEN** the app is prepared, only the jobs provider is started, and other providers start lazily

### Requirement: Installing backend files
`hanami jobs install` SHALL write the chosen backend's files, `--backend` (default `sql`) with
`--table-prefix` (default `jobs_`).

#### Scenario: Installing the SQL migrations
- **WHEN** an operator runs `hanami jobs install`
- **THEN** the SQL backend's missing migrations are written to `config/db/migrate/`

### Requirement: Clearing finished jobs
`hanami jobs clear` SHALL delete finished jobs older than `--older-than` seconds (default 86400),
optionally only on `--queue`.

#### Scenario: Clearing one queue
- **WHEN** an operator runs `hanami jobs clear --older-than=3600 --queue=mailers`
- **THEN** only finished `mailers` jobs older than an hour are deleted

### Requirement: Code reloading in workers
On Hanami 3.1 or later with code reloading on, workers SHALL reload changed code between jobs,
never during one.

#### Scenario: Editing a job in development
- **WHEN** a developer edits a job class while a worker runs another job
- **THEN** the change takes effect after that job finishes
