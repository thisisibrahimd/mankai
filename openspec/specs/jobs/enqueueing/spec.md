# jobs/enqueueing Specification

## Purpose

Defines how application code enqueues jobs through the enqueuer, which options it accepts, and the
Results it returns instead of raising.

## Requirements

### Requirement: Explicit enqueuer
Jobs SHALL be enqueued only through the injected enqueuer's `call(job_key, args = {}, **options)`,
which SHALL return `Success(envelope)` or a `Failure`, and never raise for expected outcomes.

#### Scenario: A successful enqueue
- **WHEN** a caller runs `enqueuer.call("jobs.send_welcome", {user_id: 1})`
- **THEN** it receives `Success` with the stored envelope

### Requirement: Enqueue options
The enqueuer SHALL accept `wait:` (seconds from now), `at:` (a `Time`), `queue:` and `priority:`.
`at:` and `wait:` together SHALL fail with `:invalid_options`.

#### Scenario: Scheduling an hour ahead
- **WHEN** a caller enqueues with `at: Time.now + 3600`
- **THEN** the envelope's scheduled time is one hour ahead, and the job doesn't run before it

#### Scenario: Both at and wait
- **WHEN** a caller passes both `at:` and `wait:`
- **THEN** the enqueue returns `Failure[:invalid_options, message]`

### Requirement: Enqueue failures
The enqueuer SHALL return these failures:
- `[:unknown_job, message]`, `[:invalid_args, errors]`, `[:unserializable_args, message]`
- `[:invalid_options, message]`, `[:cancelled, value]`
- `[:duplicate, existing_job_id]`, `[:backend_error, exception]`

#### Scenario: A backend error
- **WHEN** the backend raises while storing a job
- **THEN** the enqueue returns `Failure[:backend_error, exception]`

### Requirement: Batch enqueue
`call_many` SHALL take a list of `[job_key, args]` or `[job_key, args, options]` requests. If any
request fails validation, it SHALL enqueue nothing. Otherwise, it SHALL return `Success` with one
entry per request.

#### Scenario: One invalid request in a batch
- **WHEN** `call_many` receives two valid requests and one with an unknown key
- **THEN** it returns the failure, and no job is stored

#### Scenario: A duplicate in a batch
- **WHEN** a batch contains a unique job whose key is taken
- **THEN** the rest of the batch is stored, and that entry is a `Unique::Duplicate`

### Requirement: Enqueue-time callbacks and middleware
Before a job is stored, enqueue middleware and the job's `before_enqueue` callbacks SHALL run. They
MAY return a changed envelope or a `Failure` that cancels the enqueue. `after_enqueue` SHALL run
after the job is stored.

#### Scenario: A callback cancels the enqueue
- **WHEN** a `before_enqueue` callback returns `Failure(:maintenance)`
- **THEN** the enqueue returns `Failure[:cancelled, ...]`, and nothing is stored
