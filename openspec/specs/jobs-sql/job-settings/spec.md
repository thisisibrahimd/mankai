# jobs-sql/job-settings Specification

## Purpose

Defines how the SQL backend implements the job settings that need storage: unique jobs, recorded
output, preserved finished jobs and transactional jobs.

## Requirements

### Requirement: Unique keys in the database
A unique index on `<prefix>records.unique_key` SHALL hold each key. A duplicate SHALL fail its
insert inside a savepoint, so it never aborts the caller's transaction.

#### Scenario: A duplicate inside a transaction
- **WHEN** a caller enqueues a duplicate unique job inside its own transaction
- **THEN** the enqueue returns the duplicate failure, and the caller's transaction can still commit

### Requirement: Releasing unique keys
The backend SHALL clear a job's unique key when it succeeds without a period, fails, or is
discarded. Retrying a failed job by hand SHALL NOT restore its key.

#### Scenario: Retrying by hand
- **WHEN** an operator retries a failed unique job
- **THEN** another equal job can be enqueued while it waits

### Requirement: Recorded output
The backend SHALL store recorded output as JSON in `<prefix>records.output`, readable as
`backend.job(id)[:output]`. Output larger than about 60 KB SHALL be dropped, with a
`mankai.jobs.sql.output_dropped` event.

#### Scenario: Large output
- **WHEN** a job with `record_output` returns 100 KB of JSON
- **THEN** the job succeeds, no output is stored, and `output_dropped` is published

### Requirement: Preserving finished jobs
Finished jobs SHALL be kept when the backend's `preserve_finished` is true, unless the job sets
`preserve_finished = false`, in which case it SHALL be deleted when it finishes.

#### Scenario: A job that opts out
- **WHEN** a job sets `config.preserve_finished = false` and succeeds
- **THEN** its record is deleted

### Requirement: Transactional jobs
A transactional job SHALL run inside a transaction on the app's own connection, and be marked
finished in that transaction. If it fails or loses its claim, its writes SHALL roll back and the
failure SHALL be recorded afterward.

#### Scenario: A failing transactional job
- **WHEN** a transactional job writes a row and then raises
- **THEN** the row is rolled back, and the failure is recorded

#### Scenario: Enqueuing from a transactional job
- **WHEN** a transactional job enqueues another job with `in_transaction: :join`
- **THEN** the new job commits or rolls back with the first job's work
