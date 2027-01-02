# Proposal

## Why

Hanami apps that need long-running, multi-step processes have two choices today:
- glue jobs together with status columns and cron sweeps
- run a separate Temporal-style server

mankai-workflows gives them durable workflows written as plain Ruby, in Temporal's programming
model. Workflows run on the mankai-jobs workers and the SQL database they already have, so there's
no new service to operate.

## What Changes

This change is phase 1 of four, covering the durable core:

- **New gem `mankai-workflows`:**
  - `Workflow` and `Activity` base classes
  - the replay engine
  - the client (`Deps["workflows"]`)
  - an in-memory store
  - the Hanami provider and CLI
  - a test kit
- **New gem `mankai-workflows-sql`:** the durable store, with tables, an installer, a migration
  template, and `Hanami::Diagnostics` for missing workflow tables. It runs on PostgreSQL, MySQL,
  MariaDB and SQLite.
- **Workflow features:**
  - activities with retries and timeouts
  - durable timers
  - signals and queries
  - cancel and terminate
  - workflow id conflict and reuse policies
  - execution timeouts
  - deterministic helpers
  - non-determinism detection and replay testing
- **Statuses and errors follow the CNCF Serverless Workflow DSL,** so the later
  `mankai-workflows-dsl` maps onto them directly:
  - statuses: `pending`, `running`, `waiting`, `suspended`, `cancelled`, `faulted`, `completed`
  - problem values (`Mankai::Workflows::Problem`, `Data.define`) with `type`, `status`, `title`,
    `detail` and `instance`, distinct from the `Mankai::Workflows::Error < StandardError` Ruby
    exception hierarchy
- **Ids** are prefixed lowercase ULIDs from `mankai-id`, such as `run_01jf…`.
- **The default queue is `mankai-workflows`.** No Procfile change is needed:
  `hanami jobs start` runs everything.

The phases after this one:

| Phase | Change | Adds |
|---|---|---|
| 2 | `add-workflow-composition` | futures, cancellation scopes, child workflows, updates, heartbeats, versioning, continue-as-new, local activities, sagas, suspend/resume, extensibility, memo and search attributes |
| 3 | `add-workflow-events-and-schedules` | CloudEvents intake, `emit`, event subscriptions with correlation, start-on-event subscriptions and matchers, schedules |
| 4 | `add-mankai-workflows-dsl` | the CNCF Serverless Workflow DSL gem |

## Capabilities

### New Capabilities

- `workflows/definitions`: declaring workflows and activities, their inputs, signals and queries,
  and registering them explicitly.
- `workflows/execution`: history, replay, workflow tasks, durability and atomic commits.
- `workflows/determinism`: deterministic helpers, illegal-call guards, and detecting
  non-determinism.
- `workflows/activities`: scheduling activities, Results, attempts, retry policies, timeouts and
  queues.
- `workflows/timers`: durable sleep, and timeouts on waits.
- `workflows/signals-and-queries`: sending, buffering and receiving signals; answering queries.
- `workflows/lifecycle`: starting, ids, conflict and reuse policies, statuses, close reasons,
  errors, cancel, terminate, execution timeout and retention.
- `workflows/client`: the client's API for describing, listing and reading history.
- `workflows/notifications`: lifecycle notifications on the app's bus.
- `workflows/hanami-integration`: the provider, boot checks, slices, queues and CLI.
- `workflows/testing`: the test environment, time skipping, stubs, replay testing, and dual
  RSpec/Minitest contracts.
- `workflows-sql/store`: durable storage on the jobs database and `Hanami::Diagnostics`.

### Modified Capabilities

None.

## Impact

- New gems `gems/mankai-workflows` and `gems/mankai-workflows-sql`, with make targets
  (`test/workflows`, `test/workflows-sql`), the database matrix, CI jobs, principles linter
  registrations (`tools/principles/`), release setup (two trusted publishers) and AGENTS.md updates.
- Depends on `prepare-mankai-jobs-for-workflows` (`add-mankai-id` is already merged and archived).
- Docs:
  - a tutorial ("Run your first workflow")
  - guides under `docs/guides/workflows/`
  - reference pages
  - an explanation page on the engine and determinism
- The demo app gains a sample workflow.
