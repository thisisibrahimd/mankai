# Spec Delta

## Purpose

Defines how apps declare workflows and activities as Ruby classes, and how the engine finds them
through explicit, allow-listed registration only.

## ADDED Requirements

### Requirement: Workflows are Ruby classes
A workflow SHALL be a container component subclassing `Mankai::Workflows::Workflow` and defining
`run`, whose keyword arguments are the workflow's input and whose return value is its result.

#### Scenario: Running a minimal workflow
- **WHEN** a workflow class defines `run(name:)` returning `{greeting: "hi #{name}"}`
- **AND** it is started with input `{name: "ada"}`
- **THEN** the run completes with result `{"greeting" => "hi ada"}`

### Requirement: Explicit workflow registration
Only workflow types listed in the provider's `workflows` map (non-empty `String` type name to
non-empty `String` container key, copied via `dup.freeze`) SHALL be startable. A stored type name
SHALL never be turned into a constant. At boot, the provider SHALL validate map shape and verify
that each configured container key exists in the container without eagerly resolving workflow
instances (avoiding eager DB/repo boot and circular `Deps["workflows"]` dependencies); non-`Workflow`
components SHALL be rejected with `Mankai::Workflows::ConfigurationError` when resolved.

#### Scenario: Starting an unregistered type
- **WHEN** a caller starts type `billing` and the map doesn't list it
- **THEN** start returns `Failure(:unknown_workflow)`

#### Scenario: Invalid workflows map at boot
- **WHEN** `config.workflows` is not a `Hash`, has empty/non-String keys or values, or references a
  container key not registered in the container
- **THEN** boot raises `Mankai::Workflows::ConfigurationError` naming the type and the key

#### Scenario: A map entry that resolves to a non-workflow
- **WHEN** a mapped container key resolves to an object that doesn't subclass `Workflow`
- **THEN** starting or running it raises `Mankai::Workflows::ConfigurationError` naming the type and the key

### Requirement: Activities are thin container components
An activity SHALL be a container component subclassing `Mankai::Workflows::Activity`, under the
configured activities namespace (default `activities`). App base classes (`app/workflow.rb`,
`app/activity.rb`) SHALL include `# auto_register: false`. In guides and the demo app, activities
SHALL stay thin and delegate business logic to `Dry::Operation` rather than injecting repositories
directly. Any key outside the activities namespace or object not subclassing `Activity` SHALL be
refused when scheduled.

#### Scenario: Scheduling a key outside the namespace
- **WHEN** a workflow schedules `repos.user_repo` as an activity
- **THEN** the workflow faults with an error of type `configuration` naming the key

#### Scenario: Scheduling a component that isn't an activity
- **WHEN** `activities.cleanup` resolves to an object that doesn't subclass `Activity`
- **THEN** the workflow faults with an error of type `configuration`

### Requirement: Input validation
A workflow MAY declare a `dry-schema` input schema. When one is declared, start and retry SHALL
validate the input against it before anything is stored, checking key presence (`hash.key?`) so
`false` and `nil` values cannot silently bypass validation. Non-`Hash` inputs SHALL return
`Failure[:invalid_input, errors]` rather than raising `NoMethodError`.

#### Scenario: Invalid input
- **WHEN** a workflow declares that `user_id` must be an integer
- **AND** a caller starts it with `{user_id: "x"}`
- **THEN** start returns `Failure[:invalid_input, errors]`
- **AND** no run is created

### Requirement: JSON-only data & immutable values
Workflow input and results, activity input and results, signal data, and query results SHALL be
JSON values. Workflow code SHALL receive them as decoded JSON, with string keys. Public inspection
records (`Problem`, `RunDescription`, `HistoryEvent`, `Page`, `Signal`) SHALL be immutable
`Data.define` value objects and SHALL copy caller-supplied collections (`dup.freeze`) instead of
mutating them.

#### Scenario: Passing a non-JSON value
- **WHEN** a workflow schedules an activity with a `Time` object as input
- **THEN** the workflow faults with an error of type `validation` naming the argument

### Requirement: Per-type settings
A workflow class SHALL accept these settings, inherited by subclasses:
- `queue`: defaults to the provider's queue
- `execution_timeout`: no default
- `task_priority`: defaults to the provider's setting

#### Scenario: A workflow on its own queue
- **WHEN** a workflow class sets `config.queue = "billing-workflows"`
- **THEN** its workflow tasks are enqueued on `billing-workflows`
