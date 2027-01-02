# workflows/client Specification

## Purpose

Defines the client that application code uses to start, retry, inspect, list and read the history
of workflow runs, with every outcome returned as a Result.

## Requirements

### Requirement: Results everywhere
Every client method SHALL return `Success` or `Failure` for expected outcomes, and SHALL raise
only for programming or configuration errors.

#### Scenario: Describing a missing workflow
- **WHEN** a caller describes a workflow id that has never run
- **THEN** the client returns `Failure(:not_found)`

### Requirement: Handles
`start` SHALL return a handle with the workflow id, run id and type. The handle SHALL offer the
same signal, query, cancel and describe operations as the client.

#### Scenario: Using a handle
- **WHEN** a caller starts a workflow and calls `handle.signal(:approved)`
- **THEN** the signal is delivered to that run

### Requirement: Retrying a closed run
`retry(workflow_id, **input)` SHALL start a new run for the workflow id when all of its runs are
closed, using the given input or the latest run's recorded input when none is given, and SHALL
return a handle to the new run. The given input SHALL be validated as `start` does, and `retry`
SHALL take no `id_conflict` or `id_reuse` option. Prior histories and signals SHALL NOT change.
Retrying SHALL join the caller's open database transaction, if there is one.

#### Scenario: Retrying a faulted run
- **WHEN** a workflow id whose only run faulted is retried with no input
- **THEN** a new run starts with that run's input and an empty history, and the old run stays closed

#### Scenario: Retrying with new input
- **WHEN** `retry` is called with input that passes the workflow's declared input schema
- **THEN** the new run starts with that input instead of the recorded one

#### Scenario: Invalid retry input
- **WHEN** `retry` is called with input that fails the workflow's declared input schema
- **THEN** no run starts, and the client returns the same failure as `start`

#### Scenario: Retrying while a run is open
- **WHEN** `retry` is called while a run is open
- **THEN** it returns `Failure[:already_started, run_id]` and starts no run

#### Scenario: An unknown workflow id
- **WHEN** `retry` is called for an id with no runs
- **THEN** it returns `Failure(:not_found)`

#### Scenario: A run cleaned up by retention
- **WHEN** the cleanup job deleted every run for an id, and `retry` is called
- **THEN** it returns `Failure(:not_found)` and starts no run

### Requirement: Describing a workflow
`describe(workflow_id)` SHALL return the latest run's details: ids, type, status, close reason,
start and close times, result or error, and history length.

#### Scenario: Describing a completed run
- **WHEN** a caller describes a workflow whose latest run completed
- **THEN** the result includes status `completed`, the result value, and `closed_at`

### Requirement: Reading history
`history(workflow_id, run_id: nil)` SHALL return the run's events in order, as JSON, in the same
format the replay test helper accepts.

#### Scenario: Exporting a history
- **WHEN** a caller reads a run's history and saves it as JSON
- **THEN** the replay test helper can load the file

### Requirement: Listing runs
`list` SHALL filter by type and status, and return runs newest first. Its page cursor SHALL be a
run id, so pages are stable while new runs start.

#### Scenario: Paging through faulted runs
- **WHEN** a caller lists 50 `faulted` runs of type `onboarding`, then passes the last run id as
  `after`
- **THEN** the second page starts with the next older faulted run, with no repeats
