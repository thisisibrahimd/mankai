# Spec Delta

## Purpose

Maps engine and runtime failures to the spec's standard error types, URIs and statuses, so `catch`
filters and outputs follow the specification.

## ADDED Requirements

### Requirement: Standard error types
Runtime errors SHALL use the spec's types under its error base URI, with these default statuses:
- `configuration`, `validation` and `expression`: 400
- `authentication`: 401
- `authorization`: 403
- `timeout`: 408
- `communication` and `runtime`: 500

#### Scenario: A failed HTTP call
- **WHEN** an HTTP call returns status 503
- **THEN** the task error's type is the spec's `communication` URI, and its status is 503

### Requirement: Mapping core errors
Core error types SHALL map to spec types:
- `timeout` maps to `timeout`
- `validation` maps to `validation`
- `configuration` maps to `configuration`
- `activity`, `runtime`, `non_determinism` and `history_too_large` map to `runtime`
- an activity's own Failure type keeps its name, under the runtime's own URI base

#### Scenario: A custom function's business failure
- **WHEN** a custom function's activity returns `Failure[:card_expired, {}]`
- **THEN** the task error's type ends in `card_expired`, and a `catch` filter on that type matches
  it

#### Scenario: A configuration error
- **WHEN** a run faults with a core `configuration` error
- **THEN** the task error's type is the spec's `configuration` URI, and its status is 400

### Requirement: Error instance pointers
Every task error SHALL set `instance` to the JSON Pointer of the task that raised it.

#### Scenario: A nested task failure
- **WHEN** the second task of a `try` block fails
- **THEN** the error's `instance` points at that task, for example `/do/1/process/try/1/charge`

### Requirement: Accepting both URI bases
`catch` filters SHALL match an error type given under either the `open-workflow-specification.org`
or the `serverlessworkflow.io` error base.

#### Scenario: An older document's filter
- **WHEN** a filter names `https://serverlessworkflow.io/spec/1.0.0/errors/communication`
- **THEN** it catches communication errors
