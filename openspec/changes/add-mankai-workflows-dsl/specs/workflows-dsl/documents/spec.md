# Spec Delta

## Purpose

Loads CNCF Serverless Workflow documents listed in configuration, validates and compiles them, and
registers each one as a workflow type whose runs replay against the document they started with.

## ADDED Requirements

### Requirement: Explicitly listed documents
Only documents listed in the provider's `definitions` map (workflow type to file path) SHALL be
loaded. No directory SHALL be scanned, and no document submitted at runtime SHALL run.

#### Scenario: Registering a document
- **WHEN** `definitions` maps `order-flow` to `config/workflows/order_flow.yaml`
- **THEN** `workflows.start("order-flow", input: {...})` runs that document

### Requirement: YAML & JSON Schema validation at boot
Each document SHALL be parsed with `YAML.safe_load` (enforcing file size, depth, valid encoding,
and alias limits) and validated at boot against the packaged JSON Schema for its declared DSL
version with remote `$ref` disabled. Invalid documents or unsupported versions SHALL raise
`Mankai::Workflows::DSL::ConfigurationError` naming the file and JSON Pointer.

#### Scenario: An invalid document
- **WHEN** a document's task has both `call` and `run`
- **THEN** boot raises `Mankai::Workflows::DSL::ConfigurationError` naming the file and the task's
  JSON Pointer

### Requirement: Zero DB queries at boot & CLI check
Document loading and validation during `ProviderSource#start` SHALL perform zero database queries.
Checking whether removed documents still have open runs SHALL be an explicit CLI command
(`hanami workflows dsl check`).

#### Scenario: Booting with listed documents
- **WHEN** the DSL provider starts with configured documents
- **THEN** zero database queries execute during `start`

### Requirement: One workflow type per document
Each listed document SHALL be a workflow type of its own (slice-qualified when registered in a
slice). The core client, signals, queries, listing and notifications SHALL treat it exactly like a
Ruby workflow type.

#### Scenario: Listing document runs
- **WHEN** an operator lists runs of type `order-flow`
- **THEN** only runs of that document are returned, in the same format as Ruby workflows

### Requirement: Document snapshot per run
Each run SHALL record the compiled document and its SHA-256 digest at start, and SHALL replay
against that snapshot even after the file changes.

#### Scenario: Editing a document while runs are open
- **WHEN** a deploy changes `order_flow.yaml` while runs are open
- **THEN** open runs keep running the old document
- **AND** new runs use the new one

### Requirement: Subflow resolution
`run: workflow` SHALL resolve `namespace`, `name` and `version` only among listed documents.
`version: latest` SHALL pick the highest semantic version among them.

#### Scenario: Calling an unlisted subflow
- **WHEN** a document runs a subflow that no listed document matches
- **THEN** boot raises `Mankai::Workflows::DSL::ConfigurationError` naming the reference

### Requirement: Long documents continue as new automatically (bounded)
When the core suggests continuing as new, the interpreter SHALL continue as new at the next task
boundary, carrying its position, context, snapshot and workflow metadata, invisibly to the
document, subject to configurable `max_continuations` and `max_task_steps` ceilings so backward
`then` loops cannot run infinitely.

#### Scenario: A long for loop
- **WHEN** a `for` task iterates over 100,000 items
- **THEN** the run continues as new several times
- **AND** `$workflow.id`, `$workflow.startedAt` and `$context` are the same throughout
