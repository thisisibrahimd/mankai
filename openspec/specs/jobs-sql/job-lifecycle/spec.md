# jobs-sql/job-lifecycle Specification

## Purpose

Defines how a stored job moves through scheduled, ready, blocked, claimed, failed and finished
states, each held in its own table.

## Requirements

### Requirement: Job records and states
Each job SHALL have a row in `<prefix>records`, and its state SHALL be the execution table that
holds it: scheduled, ready, blocked, claimed or failed. A finished job SHALL have `finished_at` set.

#### Scenario: Enqueuing a delayed job
- **WHEN** a job is enqueued with `wait: 60`
- **THEN** its record exists and it is in the scheduled table

### Requirement: Atomic transitions
Moving a job between states SHALL delete one row and insert another in the same transaction.

#### Scenario: A crash mid-transition
- **WHEN** the process dies while moving a job from scheduled to ready
- **THEN** the job is in exactly one of the two states

### Requirement: Claiming with skip locked
Workers SHALL claim up to their number of free threads with `SELECT … FOR UPDATE SKIP LOCKED`, so
workers don't block each other.

#### Scenario: Two idle workers
- **WHEN** two workers poll a queue with 3 ready jobs
- **THEN** each job is claimed by exactly one worker

### Requirement: Claim order
Workers SHALL poll queues in the order listed, then by priority, lower first. A worker on `*` alone
SHALL take the lowest priority across all queues.

#### Scenario: Queue order beats priority
- **WHEN** a worker serves `["realtime", "default"]`, with a priority 0 job on `realtime` and a
  priority -5 job on `default`
- **THEN** it claims the `realtime` job first

### Requirement: Retries and failures
A retry SHALL move the job back to scheduled with its new envelope. A permanent failure SHALL move
it to failed with the error details, truncated to about 60 KB.

#### Scenario: A retried job
- **WHEN** a claimed job's outcome is a retry in 30 seconds
- **THEN** it is in scheduled, due 30 seconds later

### Requirement: Stored metadata
The record SHALL store the envelope's metadata, including retry counts per rule, step progress and
the locale.

#### Scenario: Resuming after a retry
- **WHEN** a resumable job is retried after completing two steps
- **THEN** the stored metadata keeps those steps

### Requirement: Times in UTC
The backend SHALL store times in UTC and compare them with the app's clock.

#### Scenario: A host in another zone
- **WHEN** the app runs with `TZ=Asia/Tokyo`
- **THEN** stored scheduled times are UTC
