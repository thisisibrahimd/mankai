# Spec Delta

## MODIFIED Requirements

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
