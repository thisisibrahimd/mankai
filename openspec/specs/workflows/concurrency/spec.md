# workflows/concurrency Specification

## Purpose

Lets a workflow run several blocks of workflow code concurrently as futures, deterministically,
and wait for all or any of them.

## Requirements

### Requirement: Futures
`async { … }` SHALL start a block of workflow code concurrently and return a future. The block MAY
use every workflow API, including activities, sleeps, waits and nested futures.

#### Scenario: Two branches of several steps
- **WHEN** a workflow starts two `async` blocks, each running two activities in sequence
- **THEN** the first activity of each branch is scheduled in the same workflow task
- **AND** each branch continues independently as its results arrive

### Requirement: Deterministic scheduling
Ready futures SHALL resume in the order their triggering events appear in history, never in
thread or timing order, so replay always interleaves them the same way.

#### Scenario: Results arriving in a different order on replay
- **WHEN** branch B's activity completed before branch A's in the original run
- **THEN** replay resumes B before A, as originally

### Requirement: Waiting for all
`wait_all(futures)` SHALL return the futures' results in the order given, once all have finished.
If any raises, it SHALL raise that error after the others finish or are cancelled per scope rules.

#### Scenario: Collecting outputs in declared order
- **WHEN** `wait_all([a, b, c])` runs and c finishes first
- **THEN** the result is `[result_a, result_b, result_c]`

### Requirement: Waiting for any
`wait_any(futures, cancel_rest: false)` SHALL return the first future to finish and its result.
With `cancel_rest: true`, the other futures SHALL be cancelled.

#### Scenario: A race with losers cancelled
- **WHEN** `wait_any([a, b], cancel_rest: true)` runs and b finishes first
- **THEN** it returns b's result
- **AND** a's pending activities and timers are cancelled
