# Spec Delta

## MODIFIED Requirements

### Requirement: Async backend
The async backend SHALL run jobs on a thread pool in the current process (`threads`, default 3),
supporting scheduling and retries, storing nothing, and giving running jobs `shutdown_timeout`
seconds (default 5) when the app stops. It SHALL accept `hung_after` (3600) and `hung_grace` (60) and
report hung runs.

#### Scenario: Stopping the app
- **WHEN** the app stops with jobs still waiting on the async backend
- **THEN** running jobs get up to 5 seconds, and waiting jobs are lost

#### Scenario: A hung run on the async backend
- **WHEN** a job without `timeout` runs on the async backend longer than `hung_after`
- **THEN** `mankai.jobs.hung` is published, and the run keeps going
