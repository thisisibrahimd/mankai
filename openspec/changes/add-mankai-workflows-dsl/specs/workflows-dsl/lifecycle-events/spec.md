# Spec Delta

## Purpose

Publishes the spec's workflow and task lifecycle CloudEvents, under both 1.x namespaces, built from
the core's notifications.

## ADDED Requirements

### Requirement: Workflow lifecycle events
The runtime SHALL publish these workflow events, as CloudEvents with the workflow's qualified name
and a timestamp:
- `started`, `suspended`, `resumed`
- `correlation-started`, `correlation-completed`
- `cancelled`, `faulted`, `completed`, `status-changed`

#### Scenario: A completed document run
- **WHEN** a document run completes
- **THEN** `org.open-workflow-specification.workflow.completed.v1` is published with the run's
  output

### Requirement: Task lifecycle events
The runtime SHALL publish these task events, with the task's JSON Pointer reference:
- `created`, `started`, `suspended`, `resumed`
- `retried`, `cancelled`, `faulted`, `completed`, `status-changed`

They SHALL be published after the task's commit, and never on replay.

#### Scenario: A retried call
- **WHEN** a call task is retried once and then completes
- **THEN** `task.started`, `task.retried` and `task.completed` are each published once

### Requirement: Both namespaces
Every lifecycle event SHALL be available under both `org.open-workflow-specification.*` and
`io.serverlessworkflow.*` types. The provider SHALL let apps choose either or both.

#### Scenario: Consumers of the older namespace
- **WHEN** the provider is set to publish both namespaces
- **THEN** each lifecycle change is published once per namespace, with otherwise identical data

### Requirement: Pre-registered lifecycle notification event
Lifecycle CloudEvents SHALL be published on the notifications bus under
`mankai.workflows_dsl.lifecycle_event` (registered up front in `ProviderSource#prepare`, or `#start`
when `notifications` registers later, carrying the CNCF `CloudEvent` whose `type` holds the
configured namespace).

#### Scenario: Observing lifecycle CloudEvents on the bus
- **WHEN** a document workflow completes with `notifications` registered before or after `prepare`
- **THEN** `mankai.workflows_dsl.lifecycle_event` is registered and published with the CloudEvent

### Requirement: Opt-in intake delivery & loop cap
Feeding lifecycle CloudEvents back into the core event intake SHALL default to `false` (explicit
opt-in) and SHALL enforce a loop-prevention depth cap so catch-all `listen` subscriptions cannot
trigger infinite workflow storms.

#### Scenario: Listening for another workflow's completion
- **WHEN** intake delivery is explicitly enabled, and workflow B listens for A's
  `workflow.completed` event
- **THEN** `mankai.workflows_dsl.lifecycle_event` is published on the bus and B receives the event
  when A completes
