# workflows/notifications Specification

## Purpose

Publishes workflow lifecycle events on the app's notifications bus, so apps and the later
telemetry gem can observe workflows without the core depending on any telemetry library.

## Requirements

### Requirement: Lifecycle notifications
The engine SHALL publish these notifications under `mankai.workflows`:
- `workflow.started`, `.completed`, `.faulted`, `.cancelled`, `.status_changed`
- `activity.scheduled`, `.started`, `.retried`, `.completed`, `.faulted`, `.timed_out`,
  `.cancelled`
- `signal.received`, `timer.fired`, `non_determinism`, `history.large`

#### Scenario: Observing a completion
- **WHEN** a run completes
- **THEN** `mankai.workflows.workflow.completed` is published with the workflow id, run id, type,
  status, close reason and time

### Requirement: Published after commit
A notification about a state change SHALL be published only after the transaction recording that
change commits, and never for a change that rolls back.

#### Scenario: A rolled-back task
- **WHEN** a workflow task schedules an activity, and its transaction rolls back
- **THEN** no `activity.scheduled` notification is published

### Requirement: Never published for replayed work
Replaying history SHALL publish no notifications for events that were already published.

#### Scenario: A long workflow's tenth task
- **WHEN** the tenth task of a run replays nine earlier activity completions
- **THEN** no notification is published for those nine activities

### Requirement: Upfront registration & zero-cost null bus
All `mankai.workflows.*` events SHALL be registered up front in `ProviderSource#prepare` (or `#start`
when `notifications` is registered later), thread-safely in `Instrumenter#register`, and documented
1:1 in `gems/mankai-workflows/README.md`. When no `notifications` bus is configured,
`Instrumenter::NULL` SHALL skip payload construction.

#### Scenario: Subscribing after prepare and before start
- **WHEN** an app subscribes to `mankai.workflows.workflow.started` after `prepare` and before `start`
- **THEN** the event is already registered and the subscriber receives notifications once runs start

### Requirement: Structured logging, monotonic durations & redaction
Payloads and logs SHALL NOT include raw workflow inputs, activity inputs/results, signal data, or
secrets. Runtime logging SHALL use structured `Hanami::UniversalLogger` keyword fields and
`logger.tagged("mankai-workflows")` (with stdlib `Logger` fallback and zero bare `Kernel#warn`), and
elapsed durations SHALL use `Process::CLOCK_MONOTONIC`.

#### Scenario: Logging without leaking sensitive payloads
- **WHEN** a workflow or activity emits a notification or structured log line
- **THEN** elapsed time uses `CLOCK_MONOTONIC` and raw inputs/results/secrets are omitted
