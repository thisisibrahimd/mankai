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

### Requirement: Delivery targets
Lifecycle events SHALL go to the notifications bus. The provider SHALL also be able to feed them
into the core event intake, so that other workflows can `listen` to them.

#### Scenario: Listening for another workflow's completion
- **WHEN** intake delivery is enabled, and workflow B listens for A's `workflow.completed` event
- **THEN** B receives it when A completes
