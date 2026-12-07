# jobs/testing Specification

## Purpose

Lets apps test code that enqueues jobs, and run enqueued jobs, with RSpec matchers, Minitest
assertions and helpers built on the memory backend.

## Requirements

### Requirement: Backend access
`Mankai::Jobs::Testing#jobs_backend` SHALL return `Hanami.app["queue.backend"]`, which must be the
memory backend, and MAY be overridden for another provider name or a slice.

#### Scenario: Clearing between examples
- **WHEN** a suite calls `jobs_backend.clear` before each example
- **THEN** each example starts with no enqueued jobs

### Requirement: Enqueue matchers
`enqueue_job(key)` SHALL check jobs enqueued by a block, and `have_enqueued_job(key)` jobs enqueued
since the last clear. Both SHALL chain `with`, `on_queue`, `with_priority`, `at` (a time within a
millisecond, or a range), and `once`, `twice` or `exactly(n)`.

#### Scenario: Matching arguments and queue
- **WHEN** a block enqueues `jobs.send_welcome` with `user_id: 1` on `mailers`
- **THEN** `expect { ... }.to enqueue_job("jobs.send_welcome").with(user_id: 1).on_queue("mailers").once`
  passes

### Requirement: Running enqueued jobs
`perform_enqueued_jobs { ... }` SHALL run the jobs a block enqueued and those they enqueue.
Without a block, it SHALL run every due job, and with `now:` every job due by that time. Both
SHALL return the outcomes.

#### Scenario: Running a retry early
- **WHEN** a job is retried for 60 seconds later, and a spec calls
  `perform_enqueued_jobs(now: Time.now + 61)`
- **THEN** the retry runs

### Requirement: Inspecting the memory backend
The memory backend SHALL expose `drain`, `enqueued` (waiting envelopes) and `failed` (failed
outcomes).

#### Scenario: Checking failures
- **WHEN** a drained job fails permanently
- **THEN** `jobs_backend.failed` includes its outcome

### Requirement: Minitest assertions
`Mankai::Jobs::Testing::Assertions` SHALL provide `assert_enqueued_job`, `assert_enqueued_jobs` and
`assert_no_enqueued_jobs`, with a block or for everything since the last clear.

#### Scenario: Counting jobs
- **WHEN** a test calls `assert_enqueued_jobs(2) { post "/signup" }`, and the request enqueues two
  jobs
- **THEN** the assertion passes
