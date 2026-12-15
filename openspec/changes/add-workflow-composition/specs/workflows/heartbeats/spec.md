# Spec Delta

## Purpose

Supports long-running activities: heartbeats with progress details, heartbeat timeouts,
cooperative cancellation of running activities, and completing activities later from outside.

## ADDED Requirements

### Requirement: Heartbeats with details
An activity SHALL be able to call `heartbeat(details)` to report liveness and JSON progress. A
retried attempt SHALL be able to read the last details it reported.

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
raise a cancellation inside the activity.

#### Scenario: Stopping a long export
- **WHEN** a workflow is cancelled while its export activity heartbeats every 10 seconds
- **THEN** within about 10 seconds, the activity's `heartbeat` raises a cancellation, and the
  activity stops

### Requirement: Async completion
An activity SHALL be able to finish without returning a result, and hand out a completion token.
`complete_activity(token, result)` SHALL complete it later. Tokens SHALL be at least 256 random
bits, stored only as digests, and valid for one completion.

#### Scenario: Completing from a webhook
- **WHEN** an activity hands its token to a payment provider, and the provider's webhook calls
  `complete_activity(token, {"paid" => true})`
- **THEN** the workflow receives `Success({"paid" => true})`

#### Scenario: Reusing a token
- **WHEN** a token that has already been used is presented again
- **THEN** `complete_activity` returns `Failure(:invalid_token)`
