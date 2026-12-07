# jobs/backend-interface Specification

## Purpose

Defines the contract that lets other gems add backends: how jobs are pushed, run through the
runner, and recorded from storage-neutral outcomes.

## Requirements

### Requirement: Required and optional methods
A backend SHALL include `Mankai::Jobs::Backend` and implement `push(envelope)`. It MAY implement
`push_many`, `run(**options)`, `push_recurring(envelope, task_key:, run_at:)`,
`clear_finished(older_than:)` and `close`. The default `push_many` SHALL call `push` per envelope.

#### Scenario: A minimal backend
- **WHEN** a backend implements only `push`
- **THEN** `call_many` stores each envelope through `push`

### Requirement: Factories
`backend` settings SHALL accept a factory that responds to `call(context)`, where `context` is a
`Mankai::Jobs::Context` with the runner, builder, registry, recurring tasks, instrumenter, logger
and clock.

#### Scenario: Building a backend
- **WHEN** the provider boots with `backend = ->(context) { MyBackend.new(context) }`
- **THEN** the lambda receives the context, and its return value becomes the backend

### Requirement: Running through the runner
A backend SHALL run each job with `runner.call(envelope, interrupted:)`. The runner SHALL never
touch storage, and SHALL return an `Outcome` with status `:succeeded`, `:discarded`, `:retry` or
`:failed`.

#### Scenario: A retry outcome
- **WHEN** the runner returns `:retry` with `retry_at` and `metadata`
- **THEN** the backend stores the envelope that `Backend.retried(envelope, outcome)` builds, to run
  at `retry_at`

### Requirement: Attempt counting
A retry outcome SHALL use up an attempt only when `counts_attempt?` is true. It SHALL be false
when `retry_reason` is `:interrupted` or `:snoozed`.

#### Scenario: An interrupted job
- **WHEN** the runner returns `:retry` with reason `:interrupted`
- **THEN** the next envelope has the same attempt count

### Requirement: Uniqueness and finished jobs
A backend that enforces uniqueness SHALL return a `Unique::Duplicate` from `push` for each job it
didn't store, and free the key when `envelope.unique.released_by?(status)` says. A backend that
keeps finished jobs SHALL store `outcome.output` and honour `envelope.preserve_finished`.

#### Scenario: Releasing a key on failure
- **WHEN** a unique job without a period fails
- **THEN** `released_by?(:failed)` is true, and the backend frees the key

### Requirement: Runtime building blocks
`Mankai::Jobs::Runtime` SHALL provide `ThreadPool`, `Timer`, and `Sleeper`, an interruptible sleep
that is safe to wake from signal handlers.

#### Scenario: Waking a sleeper from a trap
- **WHEN** a TERM handler wakes a `Sleeper`
- **THEN** the sleeping thread returns at once
