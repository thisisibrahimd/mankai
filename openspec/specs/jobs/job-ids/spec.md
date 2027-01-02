# jobs/job-ids Specification

## Purpose

Defines how mankai-jobs identifies each enqueued job, so callers, backends and administration
tools can refer to one job unambiguously.

## Requirements

### Requirement: Job id format
By default, every enqueued job SHALL receive a new id made of the prefix `job`, the delimiter `_`,
and a lowercase ULID, when its envelope is built. The id SHALL be returned in the envelope that the
enqueue returns.

#### Scenario: Enqueuing a job
- **WHEN** an app enqueues `jobs.send_welcome` with default settings
- **THEN** the returned envelope's id matches `job_` followed by 26 lowercase Crockford base32
  characters

### Requirement: Ids are opaque strings
Backends and administration methods SHALL treat job ids as opaque strings, and SHALL never derive
meaning from their format.

#### Scenario: Looking up a job by id
- **WHEN** an operator calls the SQL backend's `job(id)` with an envelope id
- **THEN** the job is found by comparing the id as a string

### Requirement: Ids survive retries and snoozes
A job SHALL keep its id across retries, snoozes, interruptions and manual retries of failed jobs.

#### Scenario: A retried job
- **WHEN** a job fails and is retried by its rules
- **THEN** the next run's envelope has the same id

### Requirement: Job ids sort by enqueue time
Default job ids from one process SHALL sort in the order the jobs were enqueued.

#### Scenario: Enqueuing several jobs in a row
- **WHEN** one process enqueues three jobs one after another
- **THEN** sorting their ids as strings gives the enqueue order

### Requirement: Configurable generator
The jobs provider SHALL accept an `id_generator` setting: a callable (`#call`) returning a
non-empty id `String` of at most 36 bytes. A non-callable `id_generator` SHALL raise
`Mankai::Jobs::ConfigurationError` at boot.

#### Scenario: Plain ULIDs without a prefix
- **WHEN** an app sets `id_generator` to a callable that returns lowercase ULIDs
- **THEN** enqueued jobs get unprefixed lowercase ULID ids

#### Scenario: Non-callable generator at boot
- **WHEN** an app sets `id_generator` to an object that does not respond to `#call`
- **THEN** starting the provider raises `Mankai::Jobs::ConfigurationError`

#### Scenario: Distinct monotonic ids after fork
- **WHEN** a process constructs the provider and forks a child, and both parent and child enqueue jobs
- **THEN** parent and child produce distinct, valid `job_` ULID ids without collisions

### Requirement: Invalid generated ids fail safely
If `id_generator` returns a non-`String`, an empty `String`, invalid UTF-8/NUL bytes, or a string
longer than 36 bytes at enqueue time, `Enqueuer#call` SHALL return
`Failure[:invalid_options, message]` stating the limit without leaking `NoMethodError`.

#### Scenario: An id that is too long or wrong type
- **WHEN** the generator returns a 40-character string or `nil`
- **THEN** `enqueuer.call` returns `Failure[:invalid_options, message]` stating the 36-character limit

### Requirement: Earlier ids remain valid
Jobs stored with UUID ids before this change SHALL keep working: they're claimed, run, retried,
discarded and looked up by id exactly as before.

#### Scenario: Retrying an old failed job
- **WHEN** a failed job with a UUID id is retried through the admin API
- **THEN** the retry succeeds and the job keeps its UUID id
