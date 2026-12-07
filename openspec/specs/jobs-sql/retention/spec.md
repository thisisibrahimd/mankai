# jobs-sql/retention Specification

## Purpose

Defines how finished jobs are deleted: per-queue retention applied by dispatchers, and explicit
clearing.

## Requirements

### Requirement: Retention per queue
`retention` SHALL map queue names, and `"*"` for unlisted queues, to seconds or `nil` (forever).
Without `"*"`, unlisted queues SHALL keep finished jobs forever.

#### Scenario: Mixed retention
- **WHEN** retention is `{"mailers" => 3600, "audit" => nil, "*" => 604800}`
- **THEN** `mailers` jobs are deleted after an hour, `audit` jobs never, and others after a week

### Requirement: Applying retention
Dispatchers SHALL apply retention every `retention_interval` seconds, and `backend.apply_retention`
SHALL do the same on demand. Retention SHALL never delete failed jobs.

#### Scenario: An old failed job
- **WHEN** a failed job is older than its queue's retention
- **THEN** it isn't deleted

### Requirement: Clearing finished jobs
`backend.clear_finished(older_than:, queue:)` and `hanami jobs clear` SHALL delete finished jobs
older than the given time, optionally on one queue.

#### Scenario: Clearing one queue
- **WHEN** an operator calls `clear_finished(older_than: Time.now.utc - 3600, queue: "mailers")`
- **THEN** only `mailers` jobs finished more than an hour ago are deleted
