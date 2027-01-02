# workflows/lifecycle Specification

## Purpose

Defines a workflow run from start to close: its ids, its conflict and reuse policies, its statuses
and close reasons, its errors, cancelling and terminating it, timeouts, and retention.

## Requirements

### Requirement: Run and workflow ids
Every run SHALL get a lowercase ULID run id prefixed `run`. A caller MAY choose the workflow id,
up to 255 characters; otherwise it SHALL be a lowercase ULID prefixed `wf`. The delimiter SHALL
be configurable, defaulting to `_`.

#### Scenario: Starting without an id
- **WHEN** a caller starts a workflow without an id
- **THEN** its workflow id matches `wf_` followed by a lowercase ULID
- **AND** its run id matches `run_` followed by a lowercase ULID

### Requirement: One open run per workflow id
At most one run per workflow id SHALL be open at a time, on every supported database. A start
whose id has an open run SHALL follow `id_conflict`: `:fail` (the default) or `:use_existing`.

#### Scenario: A duplicate start
- **WHEN** `order-7` has an open run, and a caller starts `order-7` with `id_conflict: :fail`
- **THEN** start returns `Failure[:already_started, run_id]`

#### Scenario: An idempotent start
- **WHEN** a caller starts `order-7` with `id_conflict: :use_existing`, and a run is open
- **THEN** start returns `Success` with the existing run's handle, and creates no run

### Requirement: Reusing closed ids
When a workflow id has only closed runs, start SHALL follow `id_reuse`: `:allow` (the default),
`:allow_if_faulted` or `:reject`.

#### Scenario: Rejecting reuse
- **WHEN** `report-2026-12` has a completed run, and a caller starts it with `id_reuse: :reject`
- **THEN** start returns `Failure(:id_reuse_rejected)`

### Requirement: Starting joins the caller's transaction
Start SHALL create the run and enqueue its first task in the caller's open database transaction,
if there is one.

#### Scenario: Rolled-back start
- **WHEN** an action starts a workflow inside a transaction that then rolls back
- **THEN** no run exists, and no workflow task runs

### Requirement: Statuses
A run SHALL be in one of these CNCF statuses:
- `pending`: started, before its first task
- `running`: work is scheduled
- `waiting`: only a timer, signal or event can wake it
- `suspended`
- `cancelled`
- `faulted`
- `completed`

The last three are closed.

#### Scenario: Waiting on a timer
- **WHEN** a workflow's only pending work is a 1-hour `sleep`
- **THEN** its status is `waiting`

### Requirement: Close reasons
A closed run SHALL record a close reason:
- `completed`, `continued_as_new`, `cancelled`, `terminated`, `faulted` or `timed_out`

#### Scenario: Execution timeout
- **WHEN** a run exceeds its workflow's `execution_timeout`
- **THEN** its status is `faulted`, its close reason is `timed_out`, and its error has type
  `timeout` with status 408

### Requirement: Error shape
Errors recorded by the engine SHALL have `type` (a string), `status` (an integer), and optionally
`title`, `detail`, `instance` and `details`. The core types are:
- `timeout` (408), `activity` (500), `runtime` (500)
- `validation` (400), `configuration` (400)
- `non_determinism` (500), `history_too_large` (500)

#### Scenario: An unhandled exception in workflow code
- **WHEN** workflow code raises `ArgumentError`
- **THEN** the run is `faulted` with an error of type `runtime`, status 500, and the exception's
  class and message in `details`

### Requirement: Explicit failure
`fail_workflow(type, status:, title:, detail:)` SHALL close the run as `faulted` with that error.

#### Scenario: Failing on purpose
- **WHEN** a workflow calls `fail_workflow("charge_back_failed", status: 502)`
- **THEN** the run is `faulted` with error type `charge_back_failed` and status 502

### Requirement: Cancellation
`cancel` SHALL record a cancel request. The workflow SHALL receive a cancellation at its next
wait, MAY clean up inside `shielded { … }`, and SHALL close as `cancelled`. Cancellation is a
status, not an error, so it carries no error status.

#### Scenario: Cancelling with cleanup
- **WHEN** a waiting run is cancelled, and its code rescues the cancellation to schedule a refund
  activity inside `shielded`
- **THEN** the refund activity runs
- **AND** the run then closes with status `cancelled` and close reason `cancelled`

### Requirement: Cancelling pending work
When a run closes or is cancelled, activities that haven't started SHALL be cancelled without
running, and active timers SHALL be cancelled. Activities already running SHALL finish, and their
results SHALL be discarded.

#### Scenario: A queued activity
- **WHEN** a run is cancelled while one of its activities is still queued
- **THEN** that activity never runs

### Requirement: Termination
`terminate` SHALL close a run at once as `cancelled`, with close reason `terminated`, without
running any workflow code.

#### Scenario: Terminating a stuck run
- **WHEN** an operator terminates a run that keeps failing with non-determinism errors
- **THEN** the run closes immediately, and its pending tasks exit without effect

### Requirement: Retention
Closed runs and all their records SHALL be deleted once their retention period has passed: 30
days by default, configurable. Open runs SHALL never be deleted.

#### Scenario: An old completed run
- **WHEN** a run closed 31 days ago with default retention
- **THEN** the next cleanup removes it and its history
