# Spec Delta

## MODIFIED Requirements

### Requirement: Backend events
The backend SHALL register these events when the provider starts and publish them:
- `mankai.jobs.sql.claim`, `.release_claims` (`process_id:`, `size:`)
- `.rescue_claims` (`size:`, `retried:`, `failed:`, `discarded:`, `error:`)
- `.fail_claims` (`size:`, `error:`), `.dispatch_scheduled`, `.prune_processes`,
  `.apply_retention` (`size:`)
- `.enqueue_recurring` (`task:`, `run_at:`, `enqueued:`), `.output_dropped` (`job:`, `id:`, `bytes:`)
- `.wakeup_lost` (`process_id:`, `mechanism:`, `error:`), `.wakeup_restored` (`process_id:`,
  `mechanism:`)

#### Scenario: Watching claims
- **WHEN** a worker claims 3 jobs
- **THEN** `mankai.jobs.sql.claim` is published with its process id and `size: 3`

#### Scenario: A lost listener
- **WHEN** a PostgreSQL worker's listening connection drops and later reconnects
- **THEN** `mankai.jobs.sql.wakeup_lost` is published with `mechanism: :notify` and the error class
  name, and `mankai.jobs.sql.wakeup_restored` follows once it listens again
