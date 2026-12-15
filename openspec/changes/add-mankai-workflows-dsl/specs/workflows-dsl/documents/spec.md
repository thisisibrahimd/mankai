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

### Requirement: Validation at boot
Each document SHALL be validated against the JSON Schema of the DSL version it declares. Invalid
documents, or unsupported DSL versions, SHALL raise a configuration error at boot naming the file
and the JSON Pointer of each problem.

#### Scenario: An invalid document
- **WHEN** a document's task has both `call` and `run`
- **THEN** boot raises a configuration error naming the file and the task's JSON Pointer

### Requirement: One workflow type per document
Each listed document SHALL be a workflow type of its own. The core client, signals, queries,
listing and notifications SHALL treat it exactly like a Ruby workflow type.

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
- **THEN** boot raises a configuration error naming the reference

### Requirement: Long documents continue as new automatically
When the core suggests continuing as new, the interpreter SHALL continue as new at the next task
boundary, carrying its position, context, snapshot and workflow metadata, invisibly to the
document.

#### Scenario: A long for loop
- **WHEN** a `for` task iterates over 100,000 items
- **THEN** the run continues as new several times
- **AND** `$workflow.id`, `$workflow.startedAt` and `$context` are the same throughout
