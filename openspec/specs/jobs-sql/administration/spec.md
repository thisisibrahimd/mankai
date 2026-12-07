# jobs-sql/administration Specification

## Purpose

Defines the administration API the SQL backend exposes to inspect queues and jobs and to manage
failed jobs and queues.

## Requirements

### Requirement: Counts and queues
`counts` SHALL return the number of jobs per state (`ready`, `scheduled`, `claimed`, `blocked`,
`failed`, `finished`). `queues` SHALL return each queue's `name`, `size`, `latency` and `paused`.

#### Scenario: Inspecting a backlog
- **WHEN** 40 jobs are ready on `default`
- **THEN** `queues` reports `default` with size 40

### Requirement: Pausing and clearing queues
`pause(name)` SHALL stop workers claiming from a queue until `resume(name)`. `clear_queue(name)`
SHALL delete the queue's ready jobs.

#### Scenario: Pausing mailers
- **WHEN** an operator pauses `mailers`
- **THEN** its jobs stay ready and unclaimed until it is resumed

### Requirement: Looking up a job
`job(id)` SHALL return a job's `id`, `job`, `queue`, `state`, `attempts`, `args`, `output` and
`error`, by its job id.

#### Scenario: A finished job
- **WHEN** an operator calls `job(envelope.id)` after the job succeeded
- **THEN** its state is finished

### Requirement: Listing failed jobs
`failed_jobs(limit:)` SHALL return failed jobs newest first, 100 by default, with the row id in
`:id` and the job id in `:uuid`.

#### Scenario: Default limit
- **WHEN** 150 jobs have failed and an operator calls `failed_jobs`
- **THEN** the newest 100 are returned

### Requirement: Retrying and discarding failed jobs
`retry_failed(*ids)` SHALL put failed jobs back on their queues, keeping their attempt counts, and
`discard_failed(*ids)` SHALL delete them. Both SHALL accept row or job ids, skip ids that don't
name a failed job, and return the number handled.

#### Scenario: Retrying a mix of ids
- **WHEN** an operator retries one failed job id and one succeeded job id
- **THEN** one job is retried, and the method returns 1

### Requirement: Runtime recurring tasks
With `dynamic_recurring_tasks`, `schedule_recurring(key, job:, schedule:, args:)` and
`unschedule_recurring(key)` SHALL add and remove tasks without a deploy. They SHALL be validated
like configured tasks, and a configured task with the same key SHALL win.

#### Scenario: Adding a nightly report
- **WHEN** an operator schedules `nightly_report` at runtime
- **THEN** schedulers pick it up within `recurring_reload_interval` seconds
