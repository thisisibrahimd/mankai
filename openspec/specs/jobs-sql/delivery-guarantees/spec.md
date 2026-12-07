# jobs-sql/delivery-guarantees Specification

## Purpose

Defines what the SQL backend guarantees about delivery, and what happens to running jobs when their
process stops on purpose, crashes or disappears.

## Requirements

### Requirement: At-least-once delivery
The backend SHALL deliver jobs at least once. A job MAY run more than once.

#### Scenario: A worker stopped mid-job
- **WHEN** a worker is stopped while a job runs, and the job goes back to ready
- **THEN** the job runs again

### Requirement: Graceful stops
On TERM or INT, running jobs SHALL get `shutdown_timeout` seconds. Jobs still running after it, or
on QUIT, SHALL go back to ready without using up an attempt. A resumable job SHALL pause at its
next checkpoint instead.

#### Scenario: A deploy
- **WHEN** a worker receives TERM, and a job is still running after `shutdown_timeout`
- **THEN** the job goes back to ready with its attempt count unchanged

### Requirement: Crashed processes
When a worker crashes, its claimed jobs SHALL be recorded as failed with `ProcessExitError`. When a
process is pruned, they SHALL be recorded as failed with `ProcessPrunedError`.

#### Scenario: kill -9 on a worker
- **WHEN** a worker is killed with `kill -9`
- **THEN** the supervisor fails its claimed jobs with `ProcessExitError`

### Requirement: Process failures bypass job rules
Failures from dead processes SHALL go straight to failed, without `retry_on` rules or
`max_attempts`, without `mankai.jobs.fail` or the error reporter, and SHALL publish
`mankai.jobs.sql.fail_claims`.

#### Scenario: Hearing about lost jobs
- **WHEN** a pruned process had 3 claimed jobs
- **THEN** `mankai.jobs.sql.fail_claims` is published with `size: 3` and `ProcessPrunedError`

### Requirement: Hung jobs aren't detected
Heartbeats SHALL track processes, not jobs, so a job that hangs in a live process SHALL stay claimed.

#### Scenario: A job that never returns
- **WHEN** a job blocks forever in a healthy worker
- **THEN** it stays claimed, and the job's own timeout is the only way out
