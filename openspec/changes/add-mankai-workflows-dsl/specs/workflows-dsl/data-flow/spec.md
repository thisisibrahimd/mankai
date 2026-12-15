# Spec Delta

## Purpose

Moves data through workflows and tasks the way the spec defines: input, output and export
transformations, schema validation, the shared context, and the runtime expression arguments.

## ADDED Requirements

### Requirement: Transformations in order
For the workflow and each task, the runtime SHALL validate the raw input, apply `input.from`, run
the task, apply `output.as`, validate the output, then apply `export.as` to replace `$context` and
validate it.

#### Scenario: Exporting to the context
- **WHEN** a task's `export.as` is `${ $context + {orderId: .id} }`
- **THEN** later tasks read `$context.orderId`

### Requirement: Schema validation
`input.schema`, `output.schema` and `export.schema` SHALL be validated with JSON Schema. A mismatch
SHALL raise an error of type `validation` (status 400).

#### Scenario: Invalid workflow input
- **WHEN** a run starts with input that fails the document's `input.schema`
- **THEN** start returns `Failure[:invalid_input, errors]`, and no run is created

### Requirement: Runtime arguments
Expressions SHALL have these arguments:
- `$context`, `$input`, `$output`, `$secrets`
- `$task`: `name`, `reference`, `definition`, `input`, `output`, `startedAt`
- `$workflow`: `id`, `definition`, `input`, `startedAt`
- `$runtime`: `name`, `version`, `metadata`
- `$authorization`

DateTimes SHALL offer `iso8601`, `epoch.seconds` and `epoch.milliseconds`.

#### Scenario: Reading workflow metadata
- **WHEN** an expression reads `$workflow.id` and `$runtime.name`
- **THEN** it gets the core workflow id and `mankai-workflows-dsl`

### Requirement: Deterministic timestamps
`$task.startedAt` and `$workflow.startedAt` SHALL come from the workflow's deterministic clock, and
be equal on every replay.

#### Scenario: Replaying a timestamp
- **WHEN** a task's `set` records `$task.startedAt.iso8601`, and the task is replayed
- **THEN** the recorded value is unchanged
