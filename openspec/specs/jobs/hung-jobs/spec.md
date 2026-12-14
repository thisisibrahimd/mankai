# jobs/hung-jobs Specification

## Purpose
Defines when a backend that runs jobs in its own threads considers a run hung, and how it reports
hung runs without interrupting them.

## Requirements

### Requirement: Hung runs
A run SHALL count as hung when it is still running `hung_grace` seconds after its deadline, or, for
a job without `timeout`, `hung_after` seconds after it started. The async backend and SQL workers
SHALL check their running jobs at least every 10 seconds.

#### Scenario: A job past its deadline
- **WHEN** a job with `timeout: 30` is still running 95 seconds after it started, with the default `hung_grace` of 60
- **THEN** the run is reported as hung

#### Scenario: A job without a timeout
- **WHEN** a job without `timeout` has been running for 2 hours, with the default `hung_after` of 3600
- **THEN** the run is reported as hung

### Requirement: Reporting a hung run
A hung run SHALL be reported once: the backend SHALL publish `mankai.jobs.hung` and SHALL call the
error reporter with `Mankai::Jobs::JobHungError`, whose backtrace is the backtrace of the thread
running the job.

#### Scenario: Finding where a job is stuck
- **WHEN** a job hangs in a blocking socket read
- **THEN** the error reporter receives one `JobHungError` whose backtrace ends in that read

### Requirement: Hung runs aren't interrupted
Detecting a hung run SHALL NOT raise into, kill or otherwise interrupt the thread running it. If the
run finishes later, its outcome SHALL be recorded as usual.

#### Scenario: A slow run that finishes
- **WHEN** a run is reported as hung and then returns `Success()`
- **THEN** the job is recorded as succeeded

### Requirement: Hung job errors match timeout rules
`Mankai::Jobs::JobHungError` SHALL be a subclass of `Mankai::Jobs::JobTimeoutError`, so a rule for
timeouts also matches runs recorded as hung.

#### Scenario: One rule for both
- **WHEN** a job declares `retry_on Mankai::Jobs::JobTimeoutError` and a hung run is recorded as failed with `JobHungError`
- **THEN** the rule retries it
