# Spec Delta

## Purpose

Publishes workflow lifecycle events on the app's notifications bus, so apps and the later
telemetry gem can observe workflows without the core depending on any telemetry library.

## ADDED Requirements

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
