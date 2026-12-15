# Spec Delta

## Purpose

Wires workflows into Hanami apps: the provider and its boot checks, the default queue and task
priority, the CLI, and use outside Hanami.

## ADDED Requirements

### Requirement: Provider
A `workflows` provider source SHALL register the client as `workflows`, and register the engine's
library jobs with the jobs provider through its `library_jobs` setting.

#### Scenario: Injecting the client
- **WHEN** an action includes `Deps["workflows"]`
- **THEN** it receives the client

### Requirement: Supported jobs backends
At boot, the provider SHALL require the jobs backend to be the SQL backend, with `in_transaction:
:join`, or the memory backend. Any other configuration SHALL raise a configuration error explaining
why.

#### Scenario: The inline backend
- **WHEN** the jobs provider uses the inline backend
- **THEN** booting the workflows provider raises a configuration error saying durable timers need
  the SQL or memory backend

#### Scenario: After-commit enqueueing
- **WHEN** the SQL jobs backend is configured with `in_transaction: :after_commit`
- **THEN** boot raises a configuration error saying workflow commits need `:join`

### Requirement: Same database as the jobs
With the SQL backend, workflow records SHALL be written through the jobs backend's transaction
database, including when jobs use a separate gateway. No other database setting SHALL exist.

#### Scenario: Jobs on a separate gateway
- **WHEN** the jobs backend uses `gateway: "db.gateways.jobs"`
- **THEN** workflow tables are read and written on that same database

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
`hanami workflows` SHALL offer these commands:
- `install`, which writes the SQL migration
- `list`, `show`, `history`, `export`
- `cancel`, `terminate`
- `retry`, which starts a new run for a closed workflow id; `--input` takes a JSON object, and
  omitting it reuses the latest run's recorded input

Every command that changes state SHALL require the workflow id as an argument.

#### Scenario: Exporting a history
- **WHEN** an operator runs `hanami workflows export order-7 > order-7.json`
- **THEN** the file holds the latest run's history in the replay format

#### Scenario: Retrying a closed run
- **WHEN** an operator runs `hanami workflows retry order-7` after its only run faulted
- **THEN** a new run starts with that run's input, and the command prints the new run id

#### Scenario: Retrying an open run
- **WHEN** an operator runs `hanami workflows retry order-7` while a run is open
- **THEN** the command fails with `already_started`, and no run starts

### Requirement: Use outside Hanami
The gems SHALL work without Hanami, by building the engine from a container, a jobs setup and a
store.

#### Scenario: A plain Ruby app
- **WHEN** a Ruby script builds workflows with a dry-system container and the memory backends
- **THEN** it can start and complete a workflow without Hanami loaded
