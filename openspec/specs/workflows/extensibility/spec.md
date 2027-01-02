# workflows/extensibility Specification

## Purpose

Lets apps and higher-level gems extend workflows: custom notifications from workflow code, a
pluggable payload codec, and interceptors around workflow and activity execution.

## Requirements

### Requirement: Custom notifications from workflow code
`notify(name, payload)` in workflow code SHALL publish on the pre-registered
`mankai.workflows.custom` notification event (registered up front in `ProviderSource#prepare`) with
`name:`, `payload:` (size-capped JSON), `workflow_id:`, and `run_id:` after the current task
commits, and never again on replay. Callers SHALL NOT include secrets in `payload`.

#### Scenario: A step-level event
- **WHEN** a workflow calls `notify("task.completed", {"task" => "charge"})` in a task that commits
- **THEN** one `mankai.workflows.custom` notification is published with `name: "task.completed"` and
  `payload: {"task" => "charge"}`
- **AND** later replays of that task publish nothing

### Requirement: Payload codec
The provider SHALL accept a stateless, thread-safe plain Ruby codec (`#encode` / `#decode`) that
encodes every stored payload (inputs, results, memo, signal and update data, details) before
writing, and decodes it after reading (wrapping adapter errors in `Mankai::Workflows::CodecError`
preserving `cause`). Encrypting/keyed codecs in docs SHALL read keys from `Hanami::Settings`
(`target["settings"]`), and compressing codecs SHALL bound `Zlib::Inflate` output size.

#### Scenario: Encrypting payloads at rest
- **WHEN** an app configures an encrypting codec
- **THEN** stored payload columns contain only ciphertext, and workflows see plain values

### Requirement: Interceptors
The provider SHALL accept ordered, stateless, thread-safe interceptors (`call(context) { ... }`)
receiving immutable `Data.define` `InterceptorContext` values around workflow tasks, activity
attempts, and client calls. Interceptors MAY add metadata, but SHALL NOT change recorded history.

#### Scenario: Propagating a request id
- **WHEN** a client interceptor adds `request_id` to a start's metadata, and an activity
  interceptor reads it
- **THEN** every activity of that run can log the original request id
