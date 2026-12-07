# jobs/unique-jobs Specification

## Purpose

Prevents duplicate jobs: a unique job blocks equivalent jobs while it is pending or, with a period,
until its period ends.

## Requirements

### Requirement: Blocking duplicates
A job with a `unique` setting SHALL block duplicates while it is waiting, running or retrying.
Enqueuing a duplicate SHALL return `Failure[:duplicate, existing_job_id]` and store nothing.

#### Scenario: Enqueuing twice
- **WHEN** a unique job for `user_id: 1` is pending, and another is enqueued for `user_id: 1`
- **THEN** the second enqueue returns `Failure[:duplicate, id_of_first]`

### Requirement: Duplicate identity
`by` SHALL define what makes jobs duplicates: `:args` (the default), one argument name, a list of
names (`[]` for none), or a lambda of the arguments. With `queue: true`, jobs on different queues
SHALL never be duplicates.

#### Scenario: Unique by one argument
- **WHEN** `unique` is `{by: :user_id}`, and jobs with the same `user_id` but different `note`
  are enqueued
- **THEN** the second is a duplicate

### Requirement: Release without a period
Without `period`, a job SHALL stop blocking duplicates when it succeeds, fails or is discarded.

#### Scenario: After success
- **WHEN** a unique job succeeds, and an equal job is then enqueued
- **THEN** the new job is stored

### Requirement: Periods
With `period: seconds`, a job that succeeded SHALL keep blocking duplicates until its period ends.
Periods SHALL be aligned to multiples of `period` from the Unix epoch, by enqueue time.

#### Scenario: Once per hour
- **WHEN** a job with `{by: [:report_id], period: 3600}` succeeds at 10:15, and an equal job is
  enqueued at 10:50 and another at 11:05
- **THEN** the 10:50 job is a duplicate, and the 11:05 job is stored

### Requirement: Enforced by every built-in backend
The memory, inline, async and SQL backends SHALL all enforce uniqueness.

#### Scenario: Uniqueness in tests
- **WHEN** a spec enqueues the same unique job twice on the memory backend
- **THEN** the second enqueue returns the duplicate failure
