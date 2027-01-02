# workflows/determinism Specification

## Purpose

Keeps workflow code replay-safe: deterministic helpers for time, randomness and ids, guards against
illegal calls, and detection of code that no longer matches its history.

## Requirements

### Requirement: Deterministic clock
`now` in workflow code SHALL return the time recorded for the current workflow task, the same value
on every replay of that task.

#### Scenario: Replaying a branch on the clock
- **WHEN** a workflow branches on `now.hour < 12` during a task that ran at 11:00
- **AND** the task is replayed at 15:00
- **THEN** `now` returns 11:00 and the same branch is taken

### Requirement: Deterministic randomness and ids
`random`, `uuid` and `ulid` in workflow code SHALL return the same values, in the same order, on
every replay. `ulid` SHALL return lowercase ULIDs, timed by `now`.

#### Scenario: Ids on replay
- **WHEN** a workflow generates `ulid` twice in a task
- **AND** the task is replayed
- **THEN** both calls return the same two ULIDs as before, in the same order

### Requirement: Recorded side effects
`side_effect { … }` SHALL run its block once, record its JSON result, and return the recorded
result on replay without running the block again.

#### Scenario: Reading a feature flag
- **WHEN** a workflow reads a flag inside `side_effect`, and the flag changes before a replay
- **THEN** replay returns the originally recorded value

### Requirement: Results decoded identically on first run and replay
A value from an activity, signal or side effect SHALL pass through JSON encoding and decoding
before workflow code first sees it, so the first run and every replay see equal values.

#### Scenario: Symbol keys from an activity
- **WHEN** an activity returns `{id: 1}`
- **THEN** the workflow receives `{"id" => 1}`, on the first run and on replay

### Requirement: Illegal call guard
When the guard is enabled (by default in development and test), workflow code SHALL raise an
illegal call error on clock reads, randomness, sleeping, threads, file, socket or HTTP IO, and
`ENV` access.

#### Scenario: Calling Time.now in a workflow
- **WHEN** workflow code calls `Time.now` with the guard enabled
- **THEN** the task fails with an illegal call error that names `Time.now`, the workflow and the
  line, and suggests `now`

#### Scenario: Library code that reads the clock
- **WHEN** the engine's logger reads the clock while workflow code runs
- **THEN** no error is raised

### Requirement: Blocking IO is refused
Workflow code SHALL NOT perform blocking IO or `Kernel#sleep`, whether or not the guard is enabled.
Attempts SHALL raise an illegal call error.

#### Scenario: Sleeping with Kernel#sleep
- **WHEN** workflow code calls `Kernel#sleep(1)` in production with the guard disabled
- **THEN** the task fails with an illegal call error that suggests the durable `sleep`

### Requirement: Non-determinism detection
On replay, each command the code issues SHALL be compared with the recorded event at the same
position. A mismatch SHALL fail the task without writing anything, and publish a non-determinism
notification.

#### Scenario: Activities reordered by a deploy
- **WHEN** a deploy swaps the order of two activities in a workflow with runs in progress
- **THEN** the next task for such a run fails with a non-determinism error describing the expected
  and actual commands
- **AND** the run's history is unchanged
- **AND** the task is retried with backoff until the code is fixed or the run is terminated
