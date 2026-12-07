# jobs-sql/concurrency-and-ordering Specification

## Purpose

Defines how the SQL backend enforces concurrency limits with slots and blocked jobs, and what
ordering it does and doesn't promise.

## Requirements

### Requirement: Slots and blocked jobs
A job with a concurrency limit SHALL take a slot for its key before it becomes ready. Without a free
slot, it SHALL be blocked (with `:block`) or discarded (with `:discard`). Finishing SHALL free the
slot and unblock the next job.

#### Scenario: Limit of one
- **WHEN** two jobs with `{limit: 1, key: :account_id}` for account 7 are enqueued
- **THEN** one is ready and the other is blocked until the first finishes

### Requirement: Concurrency maintenance
Dispatchers SHALL expire slots older than their `duration` and unblock waiting jobs every
`concurrency_maintenance_interval` seconds.

#### Scenario: A slot from a dead worker
- **WHEN** a slot outlives its `duration`
- **THEN** maintenance frees it and unblocks the next job

### Requirement: No ordering guarantee under limits
Limits SHALL guarantee no overlap within `duration`, but not order. Limited jobs SHALL be enqueued
one at a time, even in a batch.

#### Scenario: A batch of limited jobs
- **WHEN** `call_many` enqueues 10 limited jobs
- **THEN** each is inserted on its own

### Requirement: Paused queues and patterns
Workers SHALL skip paused queues. A `prefix*` pattern, or `*` once any queue is paused, MAY cost an
extra `DISTINCT` query per poll.

#### Scenario: A paused queue under a wildcard
- **WHEN** `mailers` is paused and a worker serves `*`
- **THEN** the worker claims no `mailers` jobs
