# Spec Delta

## Purpose

Lets apps and higher-level gems extend workflows: custom notifications from workflow code, a
pluggable payload codec, and interceptors around workflow and activity execution.

## ADDED Requirements

### Requirement: Custom notifications from workflow code
`notify(name, payload)` in workflow code SHALL publish `mankai.workflows.custom.<name>` after the
current task commits, and never again on replay.

#### Scenario: A step-level event
- **WHEN** a workflow calls `notify("task.completed", {"task" => "charge"})` in a task that commits
- **THEN** one `mankai.workflows.custom.task.completed` notification is published
- **AND** later replays of that task publish nothing

### Requirement: Payload codec
The provider SHALL accept a codec that encodes every stored payload (inputs, results, signal and
update data, details) before writing, and decodes it after reading.

#### Scenario: Encrypting payloads at rest
- **WHEN** an app configures an encrypting codec
- **THEN** stored payload columns contain only ciphertext, and workflows see plain values

### Requirement: Interceptors
The provider SHALL accept ordered interceptors that wrap workflow tasks, activity attempts and
client calls. Interceptors SHALL see the call's context and MAY add metadata, but SHALL NOT change
recorded history.

#### Scenario: Propagating a request id
- **WHEN** a client interceptor adds `request_id` to a start's metadata, and an activity
  interceptor reads it
- **THEN** every activity of that run can log the original request id
