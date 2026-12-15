# Spec Delta

## Purpose

Evaluates the DSL's runtime expressions with jq, following the spec's rules for results and errors,
while keeping evaluation deterministic under replay.

## ADDED Requirements

### Requirement: jq expressions
Runtime expressions SHALL be evaluated as jq programs, unaltered, with every runtime argument bound.

#### Scenario: Selecting input
- **WHEN** a task's `with` contains `${ .order.id }`, and its input is `{"order": {"id": 7}}`
- **THEN** the argument's value is `7`

### Requirement: Result rules
One output SHALL be the value. Several outputs SHALL become an array. No output SHALL be `null`. An
error at any point SHALL fail the whole expression.

#### Scenario: Several outputs
- **WHEN** `${ .items[].id }` runs on two items with ids 1 and 2
- **THEN** the value is `[1, 2]`

#### Scenario: An expression error
- **WHEN** an expression fails during evaluation
- **THEN** the task raises an error of type `expression` with status 400

### Requirement: Deterministic evaluation
jq's `now` SHALL return the workflow's deterministic clock. Environment and input-reading builtins
(`$ENV`, `env`, `input`, `inputs`, `input_filename`) SHALL be unavailable.

#### Scenario: Using now in an expression
- **WHEN** an expression uses `now`, and its task is replayed later
- **THEN** it evaluates to the time recorded for the original task

### Requirement: Only document expressions are evaluated
The runtime SHALL evaluate only expressions written in the document, and SHALL NOT evaluate
expression syntax found in input or event data.

#### Scenario: Expression text in input
- **WHEN** a workflow's input contains the string `"${ $secrets.token }"`
- **THEN** it is treated as a plain string

### Requirement: Strict and loose modes
In `strict` mode (the default), only `${ … }` strings SHALL be expressions. In `loose` mode, a
string that fails to evaluate SHALL be returned as is.

#### Scenario: Loose mode with plain text
- **WHEN** a document sets `evaluate.mode: loose` and has a `set` value of `hello world`
- **THEN** the value is the string `hello world`
