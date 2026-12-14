# Spec Delta

## REMOVED Requirements

### Requirement: Hung jobs aren't detected
**Reason**: Workers now detect hung runs and report them, and can restart to recover them.
**Migration**: Subscribe to `mankai.jobs.hung` or use the error reporter. Set `on_hung: :restart` to
recover hung jobs through their retry rules.

## ADDED Requirements

### Requirement: Hung jobs are reported
A worker SHALL detect and report hung runs as described in the jobs hung-jobs capability. With
`on_hung: :report`, a hung job SHALL stay claimed until it finishes or its process stops.

#### Scenario: A job that never returns
- **WHEN** a job blocks forever in a healthy worker with `on_hung: :report`
- **THEN** it is reported once as hung, and it stays claimed

### Requirement: Restarting a worker with a hung job
With `on_hung: :restart`, a worker with a hung run SHALL record that job as failed with
`JobHungError` through its retry rules, then stop as on TERM. Other running jobs SHALL get
`shutdown_timeout` seconds, as on any graceful stop.

#### Scenario: Recovering a stuck job
- **WHEN** a job with `retry_on Mankai::Jobs::JobTimeoutError` hangs in a worker with `on_hung: :restart`
- **THEN** the job is scheduled for a retry, the worker stops, and the supervisor starts a new one

#### Scenario: The hung run finishes during the stop
- **WHEN** the hung run returns after it was recorded as failed
- **THEN** its result is ignored, because the worker no longer holds its claim
