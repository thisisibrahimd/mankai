# jobs-sql/events Specification

## Purpose

Lists the events the SQL backend publishes in addition to the core job events.

## Requirements

### Requirement: Backend events
The backend SHALL register these events when the provider starts and publish them:
- `mankai.jobs.sql.claim`, `.release_claims` (`process_id:`, `size:`)
- `.rescue_claims` (`size:`, `retried:`, `failed:`, `discarded:`, `error:`)
- `.fail_claims` (`size:`, `error:`), `.dispatch_scheduled`, `.prune_processes` (`size:`)
- `.apply_retention` (`size:`, `succeeded:`, `discarded:`, `failed:`)
- `.enqueue_recurring` (`task:`, `run_at:`, `enqueued:`), `.output_dropped` (`job:`, `id:`, `bytes:`)

#### Scenario: Watching claims
- **WHEN** a worker claims 3 jobs
- **THEN** `mankai.jobs.sql.claim` is published with its process id and `size: 3`

#### Scenario: A retention pass
- **WHEN** a retention pass deletes 5 succeeded jobs and 2 failed jobs
- **THEN** `mankai.jobs.sql.apply_retention` is published with `size: 7`, `succeeded: 5`,
  `discarded: 0` and `failed: 2`

### Requirement: Wake-up events
The backend SHALL register and publish `mankai.jobs.sql.wakeup_lost` (`process_id:`, `mechanism:`,
`error:`) and `mankai.jobs.sql.wakeup_restored` (`process_id:`, `mechanism:`).

#### Scenario: A lost listener
- **WHEN** a PostgreSQL worker's listening connection drops and later reconnects
- **THEN** `mankai.jobs.sql.wakeup_lost` is published with `mechanism: :notify` and the error class
  name, and `mankai.jobs.sql.wakeup_restored` follows once it listens again
