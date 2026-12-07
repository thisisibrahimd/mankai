# jobs/recurring-tasks Specification

## Purpose

Enqueues jobs on schedules declared in configuration or YAML, validated at boot, for backends that
run schedulers.

## Requirements

### Requirement: Task definitions
The `recurring` setting SHALL map task keys to definitions with `job` and `schedule` (required),
and `args` (default `{}`), `queue`, `priority` and `description` (optional). Invalid definitions
SHALL raise an error at boot.

#### Scenario: A task without a schedule
- **WHEN** a recurring task omits `schedule`
- **THEN** boot fails with an error naming the task

### Requirement: Schedule syntax
`schedule` SHALL accept a cron line or a phrase such as `every 5 minutes` or `every day at 7am`.
Times SHALL be UTC unless the schedule names a time zone.

#### Scenario: A time zone
- **WHEN** a task's schedule is `0 7 * * * Europe/Berlin`
- **THEN** it runs at 07:00 Berlin time

### Requirement: Loading from YAML
`Recurring.load_yaml(path, env:)` SHALL read the section for the given environment. A missing file
SHALL mean no tasks.

#### Scenario: A missing file
- **WHEN** `config/recurring.yml` doesn't exist
- **THEN** `load_yaml` returns no tasks, without an error

### Requirement: Missed runs aren't backfilled
Runs that were due while no scheduler was running SHALL be skipped.

#### Scenario: A scheduler down overnight
- **WHEN** the scheduler is stopped from 01:00 to 09:00 and a task is due at 07:00
- **THEN** the 07:00 run isn't enqueued when the scheduler restarts

### Requirement: Recurring runs bypass the enqueuer
Recurring runs SHALL be stored directly by the scheduler: enqueue callbacks, enqueue middleware and
the enqueue event SHALL NOT apply, and no locale SHALL be captured. The job's contract SHALL still
check the arguments.

#### Scenario: A before_enqueue callback
- **WHEN** a recurring task enqueues a job that has a `before_enqueue` callback
- **THEN** the callback doesn't run

### Requirement: Backend support
Only backends with schedulers SHALL run recurring tasks. The built-in backends SHALL NOT run them.

#### Scenario: Recurring tasks on the memory backend
- **WHEN** an app defines recurring tasks and uses the memory backend
- **THEN** no recurring runs are enqueued
