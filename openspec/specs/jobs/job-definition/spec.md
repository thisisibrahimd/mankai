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
The registry SHALL resolve a stored key only if it is under the jobs namespace, exists in the
container, and resolves to an object that includes `Performable`. It SHALL never look up a Ruby
constant from a stored string.

#### Scenario: A key outside the namespace
- **WHEN** a caller enqueues `repos.user_repo`
- **THEN** the enqueue returns `Failure[:unknown_job, message]`

#### Scenario: A key that isn't a job
- **WHEN** `jobs.helper` resolves to an object without `Performable`
- **THEN** the enqueue returns `Failure[:unknown_job, message]`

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
The runner SHALL pass `envelope:` and `steps:` to a job's `call` only when its signature declares
them. Job arguments SHALL NOT use those names.

#### Scenario: Reading the envelope
- **WHEN** a job's `call` declares `envelope:`
- **THEN** it receives the stored envelope, with its id, attempts and metadata

### Requirement: Timeout setting
When `timeout` is set, a run that exceeds it SHALL be interrupted with
`Mankai::Jobs::JobTimeoutError`, raised inside the job and handled like any other error.

#### Scenario: Retrying a timed-out job
- **WHEN** a job with `timeout: 5` and `retry_on Mankai::Jobs::JobTimeoutError` runs for 6 seconds
- **THEN** the run is interrupted and retried according to that rule

### Requirement: Recorded output
When `record_output` is true, the value of a successful run SHALL be kept as the job's output if it
is JSON-safe. Otherwise the runner SHALL log and skip it, and the job SHALL still succeed.

#### Scenario: A non-JSON output
- **WHEN** a job with `record_output` returns `Success(Object.new)`
- **THEN** the job succeeds, and no output is stored
