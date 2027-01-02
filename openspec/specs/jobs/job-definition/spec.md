# jobs/job-definition Specification

## Purpose

Defines what a job is: a container component under the jobs namespace, identified by its key,
configured by inheritable class-level settings, and resolved only through the registry.

## Requirements

### Requirement: Jobs are container components
A job SHALL be a container component whose class includes `Mankai::Jobs::Performable`, either by
subclassing `Mankai::Jobs::Job` or by including the module. Its container key SHALL be its job key.

#### Scenario: A job in app/jobs
- **WHEN** an app defines `app/jobs/send_welcome.rb` as a `Mankai::Jobs::Job` subclass
- **THEN** its job key is `jobs.send_welcome`

#### Scenario: An operation as a job
- **WHEN** a dry-operation class in `app/jobs/` includes `Performable`
- **THEN** it can be enqueued by its key, and its `Success` or `Failure` is treated as a job result

### Requirement: Strict resolution
The registry SHALL resolve a stored key only if it is under the jobs namespace or mapped in
`library_jobs`, exists in the container, and resolves to an object that includes `Performable`. It
SHALL never look up a Ruby constant from a stored string.

#### Scenario: A key outside the namespace
- **WHEN** a caller enqueues `repos.user_repo`
- **THEN** the enqueue returns `Failure[:unknown_job, message]`

#### Scenario: A key that isn't a job
- **WHEN** `jobs.helper` resolves to an object without `Performable`
- **THEN** the enqueue returns `Failure[:unknown_job, message]`

#### Scenario: A mapped library key
- **WHEN** `library_jobs` maps `mankai.workflows.task` to a registered job component
- **THEN** enqueuing `mankai.workflows.task` succeeds

### Requirement: Job settings with defaults
A job class SHALL accept these settings, inherited by subclasses:
- `queue` (`"default"`) and `priority` (`0`), each a value or a lambda of the arguments
- `max_attempts` (`1`), `backoff` (`:polynomial`), `jitter` (`0.15`)
- `concurrency`, `unique`, `timeout` (all `nil`)
- `record_output` (`false`), `preserve_finished` (`nil`), `transactional` (`false`)

#### Scenario: Inheriting a setting
- **WHEN** a base job class sets `config.queue = "mailers"` and a subclass sets nothing
- **THEN** the subclass's jobs are enqueued on `mailers`

#### Scenario: A queue chosen from the arguments
- **WHEN** a job sets `config.queue = ->(args) { args[:priority] == "high" ? "fast" : "default" }`
- **THEN** a job enqueued with `priority: "high"` is stored on `fast`

### Requirement: Reserved keywords
The runner SHALL pass `envelope:`, `steps:` and `time_limit:` to a job's `call` only when its signature
declares them. Job arguments SHALL NOT use those names.

#### Scenario: Reading the envelope
- **WHEN** a job's `call` declares `envelope:`
- **THEN** it receives the stored envelope, with its id, attempts and metadata

#### Scenario: An argument named deadline
- **WHEN** a job is enqueued with an argument named `time_limit`
- **THEN** the enqueue returns `Failure[:invalid_args, {time_limit: ["is reserved"]}]`

### Requirement: Timeout setting
When `timeout` is set, each run SHALL have a deadline `timeout` seconds after it starts. The runner
SHALL NOT interrupt the job. A job SHALL see the deadline through `time_limit:`, and checking an
expired deadline SHALL raise `Mankai::Jobs::JobTimeoutError`, handled like any other error.

#### Scenario: Retrying a timed-out job
- **WHEN** a job with `timeout: 5` and `retry_on Mankai::Jobs::JobTimeoutError` checks its deadline after 6 seconds
- **THEN** the check raises `JobTimeoutError`, and the run is retried according to that rule

#### Scenario: Passing the remaining time to a client
- **WHEN** a job with `timeout: 30` declares `time_limit:` and reads its remaining time 10 seconds into the run
- **THEN** it gets about 20 seconds

#### Scenario: A job without a timeout
- **WHEN** a job without `timeout` declares `time_limit:`
- **THEN** its deadline never expires, and reading its remaining time returns `nil`

#### Scenario: Finishing late without checking
- **WHEN** a job with `timeout: 5` never checks its deadline and returns `Success()` after 8 seconds
- **THEN** the job is recorded as succeeded

### Requirement: Recorded output
When `record_output` is true, the value of a successful run SHALL be kept as the job's output if it
is JSON-safe. Otherwise the runner SHALL log and skip it, and the job SHALL still succeed.

#### Scenario: A non-JSON output
- **WHEN** a job with `record_output` returns `Success(Object.new)`
- **THEN** the job succeeds, and no output is stored
