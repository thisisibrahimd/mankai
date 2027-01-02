# workflows/activities Specification

## Purpose

Defines activities: the units of side-effecting work a workflow schedules, with Results, attempts,
retry policies, timeouts and queue routing.

## Requirements

### Requirement: Activities return Results
`activity(key, **input)` SHALL return `Success(value)` when the activity returns a plain value or
`Success`, and `Failure` when it returns `Failure` or exhausts its attempts.

#### Scenario: A business failure
- **WHEN** an activity returns `Failure[:card_expired, {"last4" => "4242"}]`
- **THEN** `activity` returns that Failure, and the activity isn't retried

#### Scenario: Retries exhausted
- **WHEN** an activity raises on every one of its attempts
- **THEN** `activity` returns `Failure[:activity_failed, error]`, where the error has type
  `activity` and records the exception's class and message

### Requirement: Unwrapping helper
`activity!` SHALL return the value of a `Success`, and raise an activity-failed error carrying the
Failure otherwise. If the workflow doesn't rescue it, the run SHALL fault.

#### Scenario: Unhandled failure
- **WHEN** a workflow calls `activity!` and the activity fails
- **THEN** the run ends `faulted` with the activity's error

### Requirement: Retry policy
An activity's retry policy SHALL support:
- `backoff`: constant, linear or exponential
- `delay` and `max_delay`
- `jitter` as a range of seconds
- `max_attempts`, `max_attempt_duration` and `max_duration`
- `retry_on` and `discard_on` matchers

The workflow SHALL be able to override the policy per call.

#### Scenario: Exponential backoff
- **WHEN** an activity with `backoff: :exponential, delay: 1, max_attempts: 4` raises three times,
  then succeeds
- **THEN** its attempts start about 1, 2 and 4 seconds apart, within the jitter
- **AND** `activity` returns the Success

#### Scenario: A discarded error
- **WHEN** an activity raises an error that matches `discard_on`
- **THEN** no further attempt runs, and `activity` returns the Failure

### Requirement: Attempts are fenced
Each attempt SHALL be identified by run, activity and attempt number. Results from stale attempts,
duplicate jobs or attempts after a timeout or cancellation SHALL be discarded without effect.

#### Scenario: A late result after a timeout
- **WHEN** an activity times out and its worker later returns a value
- **THEN** the value is discarded, and the workflow sees only the timeout

### Requirement: At-least-once execution
An activity SHALL run at least once per scheduling until it completes, fails or is cancelled. It MAY
run more than once after a crash, so the docs SHALL tell activities to be idempotent.

#### Scenario: A crash after the activity's side effect
- **WHEN** a worker crashes after an activity sent an email, but before the result was recorded
- **THEN** the attempt runs again

### Requirement: Opt-in transactional activities
An activity marked transactional SHALL run inside the transaction that records its result, so its
writes to the app database commit exactly once with that result.

#### Scenario: A transactional activity that raises
- **WHEN** a transactional activity inserts a row and then raises
- **THEN** the row is rolled back, and the attempt is retried according to its policy

### Requirement: Activity timeouts
Activities SHALL support schedule-to-start, start-to-close and schedule-to-close timeouts. Expiry
SHALL be enforced by the engine even if the activity's thread is stuck, and reported as an error
of type `timeout`.

#### Scenario: Start-to-close exceeded
- **WHEN** an activity with `start_to_close_timeout: 30` and attempts remaining runs for 31 seconds
- **THEN** that attempt is marked timed out, and a new attempt is scheduled

#### Scenario: Schedule-to-close exceeded
- **WHEN** an activity's `schedule_to_close_timeout` passes while it is still retrying
- **THEN** `activity` returns `Failure[:activity_failed, error]` with an error of type `timeout`

### Requirement: Queue routing
An activity SHALL run on the queue named in the call, else its class's queue, else `default`.
Activities are app jobs, so this keeps them on the same `default` queue as other mankai-jobs,
separate from the workflow tasks on `mankai-workflows`.

#### Scenario: Routing to GPU workers
- **WHEN** a workflow calls `activity("activities.transcode", queue: "gpu", video_id: 1)`
- **THEN** the activity's job is enqueued on `gpu` and only workers serving `gpu` run it
