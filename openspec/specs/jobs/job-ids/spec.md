# jobs/job-ids Specification

## Purpose

Defines how mankai-jobs identifies each enqueued job, so callers, backends and administration
tools can refer to one job unambiguously.

## Requirements

### Requirement: Job id format
Every enqueued job SHALL receive a new random UUID (version 4) as its id when its envelope is
built. The id SHALL be returned in the envelope that the enqueue returns.

#### Scenario: Enqueuing a job
- **WHEN** an app enqueues `jobs.send_welcome`
- **THEN** the returned envelope's `id` is a 36-character UUID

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
