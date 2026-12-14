# jobs-sql/retention Specification

## Purpose

Defines how finished jobs are deleted: per-queue retention applied by dispatchers, and explicit
clearing.

## Requirements

### Requirement: Retention per queue
`retention` SHALL map queue names, and `"*"` for unlisted queues, to a retention value. Without
`"*"`, unlisted queues SHALL keep jobs in every state forever. A retention value SHALL be one of:
- seconds, which applies to succeeded and discarded jobs and keeps failed jobs forever
- `nil`, which keeps the queue's jobs forever
- a hash with any of the keys `succeeded`, `discarded` and `failed`, each mapping to seconds or
  `nil`; a state left out of the hash SHALL be kept forever

#### Scenario: Mixed retention
- **WHEN** retention is `{"mailers" => 3600, "audit" => nil, "*" => 604800}`
- **THEN** succeeded and discarded `mailers` jobs are deleted after an hour, `audit` jobs never, and
  others after a week, and no failed job is deleted

#### Scenario: Retention per state
- **WHEN** retention is `{"*" => {succeeded: 86400, discarded: 604800, failed: 2592000}}`
- **THEN** succeeded jobs are deleted after a day, discarded jobs after a week, and failed jobs 30
  days after they failed

#### Scenario: A state left out
- **WHEN** retention is `{"*" => {failed: 2592000}}`
- **THEN** failed jobs are deleted 30 days after they failed, and succeeded and discarded jobs are
  kept forever

#### Scenario: An unknown state
- **WHEN** the backend is built with retention `{"*" => {finished: 3600}}`
- **THEN** building the backend raises a configuration error that lists `succeeded`, `discarded`
  and `failed`

### Requirement: Applying retention
Dispatchers SHALL apply retention every `retention_interval` seconds, and `backend.apply_retention`
SHALL do the same on demand. A succeeded or discarded job's age SHALL be measured from when it
finished, and a failed job's age from when it last failed. Retention SHALL delete failed jobs only
for queues whose retention value has a `failed` entry with seconds.

#### Scenario: An old failed job
- **WHEN** retention is `{"*" => 3600}` and a failed job failed a week ago
- **THEN** it isn't deleted

#### Scenario: A failed job retried by hand
- **WHEN** a job failed 40 days ago, was retried by hand yesterday and failed again, and its queue
  keeps failed jobs for 30 days
- **THEN** it isn't deleted

### Requirement: Clearing finished jobs
`backend.clear_finished(older_than:, queue:)` and `hanami jobs clear` SHALL delete succeeded and
discarded jobs that finished before the given time, optionally on one queue.
`backend.clear_failed(older_than:, queue:)` SHALL delete failed jobs that failed before the given
time, optionally on one queue, and return how many it deleted.

#### Scenario: Clearing one queue
- **WHEN** an operator calls `clear_finished(older_than: Time.now.utc - 3600, queue: "mailers")`
- **THEN** only `mailers` jobs finished more than an hour ago are deleted

#### Scenario: Clearing failed jobs
- **WHEN** an operator calls `clear_failed(older_than: Time.now.utc - 86400)`
- **THEN** jobs that failed more than a day ago are deleted, and no succeeded or discarded job is

### Requirement: Retention keeps unique keys
Retention and clearing SHALL NOT delete a succeeded job whose unique period hasn't ended, whatever
its state's retention, so the job's unique key keeps blocking duplicates for the whole period.

#### Scenario: A short retention and a long period
- **WHEN** a job with a one-day unique period succeeds and its queue keeps succeeded jobs for an hour
- **THEN** its row stays until one day after it was enqueued, and a duplicate enqueued meanwhile is
  rejected
