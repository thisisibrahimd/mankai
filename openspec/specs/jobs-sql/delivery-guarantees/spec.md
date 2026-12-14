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
When a worker crashes, its claimed jobs SHALL be rescued with `ProcessExitError`. When a process is
pruned, they SHALL be rescued with `ProcessPrunedError`, and claims held by a process that no longer
exists SHALL be rescued with `ProcessMissingError`. All three errors inherit from
`Mankai::Jobs::WorkerLostError`.

#### Scenario: kill -9 on a worker
- **WHEN** a worker is killed with `kill -9`
- **THEN** the supervisor rescues its claimed jobs with `ProcessExitError`

### Requirement: Process failures follow job rules
A rescued job SHALL be treated like a run that raised the process error: its `discard_on` and
`retry_on` rules and `max_attempts` decide whether it is retried, discarded or failed, and the
matching `mankai.jobs` event and error reporting follow, as for any failed run. A job whose class
can't be loaded SHALL be recorded as failed.

#### Scenario: Retrying lost jobs
- **WHEN** a job declares `retry_on Mankai::Jobs::WorkerLostError, attempts: 5` and its worker is
  killed
- **THEN** the job is scheduled to run again under that rule

### Requirement: Rescue events
Each rescue SHALL publish `mankai.jobs.sql.rescue_claims` with the counts per outcome, and
`mankai.jobs.sql.fail_claims` with the number recorded as failed, when there are any.

#### Scenario: Hearing about lost jobs
- **WHEN** a pruned process had 3 claimed jobs, 2 of which allow another attempt
- **THEN** `mankai.jobs.sql.rescue_claims` is published with `size: 3`, `retried: 2`, `failed: 1`
  and `ProcessPrunedError`, and `mankai.jobs.sql.fail_claims` with `size: 1`

### Requirement: Hung jobs are reported
A worker SHALL detect and report hung runs as described in the jobs hung-jobs capability. With
`on_hung: :report`, a hung job SHALL stay claimed until it finishes or its process stops.

#### Scenario: A job that never returns
- **WHEN** a job blocks forever in a healthy worker with `on_hung: :report`
- **THEN** it is reported once as hung, and it stays claimed

### Requirement: Restarting a worker with a hung job
With `on_hung: :restart`, a worker with a hung run SHALL record that job as failed with
`JobHungError` through its retry rules, then stop as on TERM. Other running jobs SHALL get
`shutdown_timeout` seconds, as on any graceful stop.

#### Scenario: Recovering a stuck job
- **WHEN** a job with `retry_on Mankai::Jobs::JobTimeoutError` hangs in a worker with `on_hung: :restart`
- **THEN** the job is scheduled for a retry, the worker stops, and the supervisor starts a new one

#### Scenario: The hung run finishes during the stop
- **WHEN** the hung run returns after it was recorded as failed
- **THEN** its result is ignored, because the worker no longer holds its claim
