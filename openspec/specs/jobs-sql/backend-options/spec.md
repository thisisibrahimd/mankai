# jobs-sql/backend-options Specification

## Purpose

Defines the options accepted by `Mankai::Jobs::SQL.backend(...)` and their defaults, including the
worker, dispatcher and hook settings.

## Requirements

### Requirement: Backend options and defaults
`Mankai::Jobs::SQL.backend` SHALL accept: `gateway` (`"db.gateway"`), `table_prefix` (`"jobs_"`),
`preserve_finished` (`true`), `in_transaction` (`:join`), `scheduler` (`true`),
`dynamic_recurring_tasks` (`false`), `recurring_reload_interval` (5), `retention` (`{}`) and
`retention_interval` (600).

#### Scenario: Default gateway
- **WHEN** the backend is built without `gateway`
- **THEN** it uses the container's `db.gateway`

### Requirement: Process timing options
The backend SHALL accept `heartbeat_interval` (60), `alive_threshold` (300), `shutdown_timeout` (5),
`fork_boot_timeout` (300) and `silence_polling` (`true`), all times in seconds.

#### Scenario: A slow-booting fork
- **WHEN** a forked process doesn't register within `fork_boot_timeout`
- **THEN** the supervisor kills and replaces it

### Requirement: Gateway forms
`gateway` SHALL accept a container key, a ROM gateway or a `Sequel::Database`.

#### Scenario: A separate jobs database
- **WHEN** `gateway` is `"db.gateways.jobs"`
- **THEN** jobs are stored in that gateway's database

### Requirement: Worker options
Each `workers` entry SHALL accept `queues` (`["*"]`; exact names, `prefix*` or `*`), `threads` (3),
`processes` (1) and `polling_interval` (0.1).

#### Scenario: Two kinds of worker
- **WHEN** `workers` has an entry for `["realtime", "default"]` with 2 processes and one for
  `["low*"]`
- **THEN** `hanami jobs start` runs three worker processes

### Requirement: Dispatcher options
Each `dispatchers` entry SHALL accept `polling_interval` (1), `batch_size` (500) and
`concurrency_maintenance_interval` (600).

#### Scenario: Moving due jobs in batches
- **WHEN** 1200 jobs are due and `batch_size` is 500
- **THEN** a dispatcher moves at most 500 per poll

### Requirement: Silenced polling
With `silence_polling`, processes SHALL poll through a second connection pool of the same size,
without the app's SQL logging.

#### Scenario: Turning it off
- **WHEN** `silence_polling` is false
- **THEN** polling uses the app's pool, and its queries appear in the SQL log

### Requirement: Process hooks
`hooks` SHALL accept a callable or array of callables for `supervisor_start`, `supervisor_stop`,
`worker_start`, `worker_stop`, `dispatcher_start`, `dispatcher_stop`, `scheduler_start` and
`scheduler_stop`, called with the process inside it. A raising hook SHALL be logged and ignored.

#### Scenario: A hook that raises
- **WHEN** a `worker_start` hook raises
- **THEN** the error is logged, and the worker keeps running

### Requirement: Pool size warning
Each worker process SHALL need `threads + 2` connections, and the backend SHALL log a warning when
the pool is smaller.

#### Scenario: A small pool
- **WHEN** a worker has 5 threads and the pool allows 4 connections
- **THEN** a warning is logged
