# jobs-sql/recurring Specification

## Purpose

Defines how the SQL backend's schedulers enqueue recurring tasks exactly once per run, even with
several schedulers.

## Requirements

### Requirement: Once per run
Each recurring run SHALL be recorded with a unique `(task_key, run_at)` row, so it is enqueued once
even when several schedulers run.

#### Scenario: Two schedulers
- **WHEN** two schedulers both reach a task's 07:00 run
- **THEN** one job is enqueued, and the other scheduler's `enqueue_recurring` event has
  `enqueued: false`

### Requirement: Runtime task reloading
With `dynamic_recurring_tasks`, schedulers SHALL check for changed runtime tasks every
`recurring_reload_interval` seconds.

#### Scenario: Unscheduling a task
- **WHEN** an operator unschedules a runtime task
- **THEN** no new runs are enqueued after the next reload
