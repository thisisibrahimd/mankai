# jobs/resumable-jobs Specification

## Purpose

Lets long jobs split their work into named steps with cursors, so interrupted or retried runs
resume where they stopped instead of starting over.

## Requirements

### Requirement: Named steps
A job that declares `steps:` SHALL receive a `Steps` object. Completed steps SHALL be skipped
when the job runs again.

#### Scenario: Retrying after the second step fails
- **WHEN** a job with steps `download`, `process` and `finish` fails during `process` and is
  retried
- **THEN** `download` is skipped on the retry

### Requirement: Cursors and checkpoints
Inside a step, `advance!(value)` SHALL save the cursor. An unfinished step SHALL resume with
`step.cursor` set to the last saved value.

#### Scenario: Resuming a row import
- **WHEN** a step advances through rows 1–500, and the run is interrupted
- **THEN** the next run's `step.cursor` is 500

### Requirement: Pausing when a worker stops
If the worker is stopping when the job reaches a checkpoint, the job SHALL be enqueued again
without using up an attempt.

#### Scenario: A deploy during an import
- **WHEN** a worker receives TERM while a resumable job is advancing
- **THEN** the job pauses at its next checkpoint, and its attempts are unchanged

### Requirement: Progress survives retries
A retried job SHALL keep its recorded step progress.

#### Scenario: A retry after an error
- **WHEN** a resumable job raises after completing two steps
- **THEN** the retry starts at the third step

### Requirement: Not with transactional jobs
A transactional job that declares `steps:` SHALL fail with a configuration error, because rolling
back would undo recorded progress.

#### Scenario: Combining the two
- **WHEN** a job with `transactional: true` runs with `steps:`
- **THEN** it fails with a configuration error explaining the conflict

### Requirement: Checkpoints enforce the timeout
A checkpoint SHALL raise `Mankai::Jobs::JobTimeoutError` once the run's deadline has passed, after
recording the progress saved so far. A stopping worker SHALL take precedence: the job pauses instead.

#### Scenario: An import that runs out of time
- **WHEN** a resumable job with `timeout: 60` and `retry_on Mankai::Jobs::JobTimeoutError` advances past 60 seconds
- **THEN** its next checkpoint raises `JobTimeoutError`, and the retry resumes from the last saved cursor

#### Scenario: Out of time during a deploy
- **WHEN** a resumable job reaches a checkpoint after its deadline while its worker is stopping
- **THEN** the job pauses without using up an attempt
