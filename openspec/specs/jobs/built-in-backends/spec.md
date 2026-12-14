# jobs/built-in-backends Specification

## Purpose

Provides three backends inside mankai-jobs, for tests, scripts and trying jobs without a database,
each ignoring the features it can't support.

## Requirements

### Requirement: Memory backend
The memory backend SHALL hold jobs in memory until `drain` runs the due ones. It SHALL support
scheduling, retries, snoozes, uniqueness and timeouts, run jobs first in, first out, and ignore
priority, concurrency limits and `transactional`.

#### Scenario: Draining in a test
- **WHEN** a spec enqueues two jobs and calls `drain`
- **THEN** both run in enqueue order, and `drain` returns their outcomes

### Requirement: Inline backend
The inline backend SHALL run each job once, immediately, in the enqueuing code, ignoring scheduling
and retries. With `raise_on_failure` (default `true`), a job that doesn't succeed SHALL make the
enqueue return `Failure[:backend_error, JobFailedError]`.

#### Scenario: A failing job in a script
- **WHEN** a script enqueues a job that fails on the inline backend with default options
- **THEN** the enqueue returns `Failure[:backend_error, Mankai::Jobs::JobFailedError]`

#### Scenario: Logging only
- **WHEN** `raise_on_failure` is false, and the job fails
- **THEN** the failure is logged, and the enqueue succeeds

### Requirement: Async backend
The async backend SHALL run jobs on a thread pool in the current process (`threads`, default 3),
supporting scheduling and retries, storing nothing, and giving running jobs `shutdown_timeout`
seconds (default 5) when the app stops. It SHALL accept `hung_after` (3600) and `hung_grace` (60) and
report hung runs.

#### Scenario: Stopping the app
- **WHEN** the app stops with jobs still waiting on the async backend
- **THEN** running jobs get up to 5 seconds, and waiting jobs are lost

#### Scenario: A hung run on the async backend
- **WHEN** a job without `timeout` runs on the async backend longer than `hung_after`
- **THEN** `mankai.jobs.hung` is published, and the run keeps going

### Requirement: Unsupported settings are ignored
A backend SHALL enqueue and run a job even when the job uses settings the backend doesn't support.

#### Scenario: A concurrency limit on the async backend
- **WHEN** a job with a concurrency limit is enqueued on the async backend
- **THEN** it runs, without the limit

### Requirement: No worker processes
`hanami jobs start` SHALL stop with an error when the backend is a built-in backend.

#### Scenario: Starting workers on the memory backend
- **WHEN** an operator runs `hanami jobs start` with the memory backend
- **THEN** the command exits with an error explaining that the backend has no worker processes
