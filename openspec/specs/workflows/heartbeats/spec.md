# workflows/heartbeats Specification

## Purpose

Supports long-running activities: heartbeats with progress details, heartbeat timeouts,
cooperative cancellation of running activities, and completing activities later from outside.

## Requirements

### Requirement: Heartbeats with details
An activity SHALL be able to call `heartbeat(details)` to report liveness and size-capped JSON
progress, throttled via `Process::CLOCK_MONOTONIC` (never holding a mutex across DB I/O). A retried
attempt SHALL be able to read the last details it reported.

#### Scenario: Resuming from progress
- **WHEN** an import activity heartbeats `{"row" => 5000}`, and its worker crashes
- **THEN** the next attempt reads `{"row" => 5000}` and continues from there

### Requirement: Heartbeat timeout
An activity with `heartbeat_timeout` SHALL be timed out when no heartbeat arrives within that time,
with an error of type `timeout`, and retried if its policy allows.

#### Scenario: A hung worker
- **WHEN** an activity with `heartbeat_timeout: 30` stops heartbeating for 31 seconds
- **THEN** its attempt is timed out, and a new attempt is scheduled

### Requirement: Cancelling running activities
When a running activity's workflow or scope is cancelled, the activity's next `heartbeat` SHALL
raise `Mankai::Workflows::CancelledError` (`< Mankai::Workflows::Error`) inside the activity.

#### Scenario: Stopping a long export
- **WHEN** a workflow is cancelled while its export activity heartbeats every 10 seconds
- **THEN** within about 10 seconds, the activity's `heartbeat` raises `CancelledError`, and the
  activity stops

### Requirement: Async completion
An activity SHALL be able to finish without returning a result and hand out a one-time completion
token. `complete_activity(token, result)` and `fail_activity(token, problem)` SHALL resolve it
later, returning `Failure(:invalid_token)` when already used, timed out, or malformed.

#### Scenario: Completing from a webhook
- **WHEN** an activity hands its token to a payment provider, and the provider's webhook calls
  `complete_activity(token, {"paid" => true})`
- **THEN** the workflow receives `Success({"paid" => true})`

### Requirement: Async completion token security
Completion tokens SHALL carry at least 256 random bits, be stored only as SHA-256 digests under a
unique index, be compared timing-safely in Ruby, and be invalidated on timeout or run close.
Non-String or malformed tokens SHALL return `Failure(:invalid_token)` without raising
`NoMethodError`.

#### Scenario: Reusing or presenting a malformed token
- **WHEN** a token that has already been used, timed out, or is non-String/malformed is presented
- **THEN** `complete_activity` and `fail_activity` return `Failure(:invalid_token)`
