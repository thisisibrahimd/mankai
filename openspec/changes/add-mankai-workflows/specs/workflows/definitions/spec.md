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
Only workflow types listed in the provider's `workflows` map (type name to container key) SHALL be
startable. A stored type name SHALL never be turned into a constant.

#### Scenario: Starting an unregistered type
- **WHEN** a caller starts type `billing` and the map doesn't list it
- **THEN** start returns `Failure(:unknown_workflow)`

#### Scenario: A map entry that isn't a workflow
- **WHEN** the map points a type at a component that doesn't subclass `Workflow`
- **THEN** boot raises a configuration error naming the type and the key

### Requirement: Activities are container components
An activity SHALL be a container component subclassing `Mankai::Workflows::Activity`, under the
configured activities namespace (default `activities`). Any other key or object SHALL be refused
when scheduled.

#### Scenario: Scheduling a key outside the namespace
- **WHEN** a workflow schedules `repos.user_repo` as an activity
- **THEN** the workflow faults with an error of type `configuration` naming the key

#### Scenario: Scheduling a component that isn't an activity
- **WHEN** `activities.cleanup` resolves to an object that doesn't subclass `Activity`
- **THEN** the workflow faults with an error of type `configuration`

### Requirement: Input validation
A workflow MAY declare an input schema. When one is declared, start SHALL validate the input
against it before anything is stored.

#### Scenario: Invalid input
- **WHEN** a workflow declares that `user_id` must be an integer
- **AND** a caller starts it with `{user_id: "x"}`
- **THEN** start returns `Failure[:invalid_input, errors]`
- **AND** no run is created

### Requirement: JSON-only data
Workflow input and results, activity input and results, signal data, and query results SHALL be
JSON values. Workflow code SHALL receive them as decoded JSON, with string keys.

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
