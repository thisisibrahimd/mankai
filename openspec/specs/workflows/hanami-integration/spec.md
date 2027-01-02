# workflows/hanami-integration Specification

## Purpose

Wires workflows into Hanami apps: the provider and its boot checks, the default queue and task
priority, the CLI, and use outside Hanami.

## Requirements

### Requirement: Provider lifecycle
The `workflows` provider SHALL implement `prepare`, `start`, and `stop`:
- `prepare` SHALL register `mankai.workflows.*` on `notifications` when present, without caching a
  null instrumenter if `notifications` registers later.
- `start` SHALL reset memoized collaborators, validate config idempotently (0 threads, 0 DB
  queries), and register `workflows` and library job components.
- `stop` SHALL be idempotent and never close a shared `jobs_backend` or `transaction_database`.

#### Scenario: Injecting the client
- **WHEN** an action includes `Deps["workflows"]`
- **THEN** it receives the client

#### Scenario: Late notifications registration and retry after ConfigurationError
- **WHEN** `prepare` runs before `notifications` is registered, `start` fails on invalid config, and
  `start` is retried after fixing config and registering `notifications`
- **THEN** `start` succeeds with 0 threads spawned and registers all `mankai.workflows.*` events

### Requirement: Explicit library_jobs wiring
At `start`, the provider SHALL verify read-only that the jobs provider's `library_jobs` maps
`Mankai::Workflows::LIBRARY_JOBS`, raising an actionable `Mankai::Workflows::ConfigurationError`
showing the exact `config/providers/queue.rb` line to add if missing.

#### Scenario: Missing library_jobs wiring in queue provider
- **WHEN** `:workflows` starts without `Mankai::Workflows::LIBRARY_JOBS` configured on `:queue`
- **THEN** boot raises `Mankai::Workflows::ConfigurationError` showing how to configure `config.library_jobs`

### Requirement: Supported jobs backends and custom stores
Unless an explicit custom `config.store` implementing the documented store contract is configured,
the provider SHALL require the jobs backend at boot to be the SQL backend (with
`in_transaction_mode == :join` and `on_hung_mode == :report`) or the memory backend. Any other
configuration SHALL raise `Mankai::Workflows::ConfigurationError` explaining why.

#### Scenario: The inline backend
- **WHEN** the jobs provider uses the inline backend without a custom `config.store`
- **THEN** booting the workflows provider raises `Mankai::Workflows::ConfigurationError` saying
  durable timers need the SQL or memory backend

#### Scenario: After-commit enqueueing or restart hung mode
- **WHEN** the SQL jobs backend is configured with `in_transaction: :after_commit` or
  `on_hung: :restart`
- **THEN** boot raises `Mankai::Workflows::ConfigurationError` saying workflow commits need `:join`
  and `:report`

#### Scenario: Custom store adapter
- **WHEN** a caller supplies a plain Ruby object implementing the store contract via `config.store`
- **THEN** the provider uses that store without subclassing internal private classes

### Requirement: Same database as the jobs
With the SQL backend, workflow records SHALL be written through the jobs backend's
`transaction_database`, including when jobs use a separate gateway. No other database setting SHALL
exist.

#### Scenario: Jobs on a separate gateway
- **WHEN** the jobs backend uses `gateway: "db.gateways.jobs"`
- **THEN** workflow tables are read and written on that same database

### Requirement: Slices as boundaries
The `workflows` provider SHALL work independently inside any Hanami slice, sharing the app's
`queue.backend` / store without closing shared resources when the slice stops. Unqualified slice
workflow types and activity keys SHALL be slice-qualified (e.g. `"billing:activities.charge"`),
resolving `Deps[...]` strictly from the owning slice's container and tolerating partial loading via
`HANAMI_SLICES`.

#### Scenario: Slice provider sharing the app jobs backend
- **WHEN** a `billing` slice registers `:workflows` sharing `Hanami.app["queue.backend"]` and then
  the slice stops
- **THEN** the app's jobs backend and database pool remain open and usable

### Requirement: Default queue
Workflow tasks SHALL be enqueued on `mankai-workflows`, unless the provider or the workflow class
names another queue. The engine's other library jobs (`mankai.workflows.timer_fired`,
`mankai.workflows.activity_watchdog`, `mankai.workflows.cleanup`, and phase 3's
`mankai.workflows.schedule_tick` and `mankai.workflows.event_cleanup`) SHALL use the same default.
Activities are app jobs and keep the jobs `default` queue unless the call or class names a queue.

#### Scenario: Default configuration
- **WHEN** a workflow is started with default settings
- **THEN** its workflow task is enqueued on `mankai-workflows`

#### Scenario: Default queues for a workflow with a timer and an activity
- **WHEN** a workflow schedules a timer and an activity with no explicit queues
- **THEN** the workflow task and `timer_fired` job are enqueued on `mankai-workflows`, and the
  activity's job on `default`

### Requirement: Workflow task priority
Workflow tasks SHALL be enqueued with priority `-10` by default, so they run ahead of
default-priority jobs on a shared queue. The priority SHALL be configurable.

#### Scenario: A worker serving one queue
- **WHEN** a worker serves `mankai-workflows`, and that queue has an ordinary job of priority 0
  and a workflow task waiting
- **THEN** the workflow task is claimed first

### Requirement: No new processes
Workflow tasks, activities, timers and watchdogs SHALL all run in the processes started by `hanami
jobs start`. Using workflows SHALL need no extra Procfile line.

#### Scenario: Default Procfile
- **WHEN** an app runs only `web` and `worker: bundle exec hanami jobs start`, with workers serving
  `mankai-workflows` and `default`
- **THEN** workflows start, wait, run activities and complete

### Requirement: CLI
`hanami workflows` SHALL provide `install`, `list`, `show`, `history`, `export`, `cancel`,
`terminate`, and `retry`. `install` SHALL be strictly additive—writing an editable, idempotent SQL
migration and printing setup snippets without editing `config/`. Every state-changing command SHALL
require the workflow id argument; `retry --input` SHALL parse strict JSON objects only.

#### Scenario: Exporting a history
- **WHEN** an operator runs `hanami workflows export order-7 > order-7.json`
- **THEN** the file holds the latest run's history in the replay format

#### Scenario: Retrying a closed run
- **WHEN** an operator runs `hanami workflows retry order-7` after its only run faulted
- **THEN** a new run starts with that run's input, and the command prints the new run id

#### Scenario: Retrying an open run or with invalid JSON input
- **WHEN** an operator runs `hanami workflows retry order-7` while a run is open, or passes non-Hash
  JSON to `--input`
- **THEN** the command fails with `already_started` or an actionable validation error, and no run starts

### Requirement: Use outside Hanami
The gems SHALL work without Hanami loaded (zero `hanami` runtime dependency in gemspecs; optional
requires guarded by exact `LoadError#path`), by building the engine from a container, a jobs setup
and a store. Outside Hanami, `guard_calls` SHALL default to `false` unless explicitly enabled.

#### Scenario: A plain Ruby app
- **WHEN** a Ruby script builds workflows with a dry-system container and the memory backends
- **THEN** it can start and complete a workflow without Hanami loaded
