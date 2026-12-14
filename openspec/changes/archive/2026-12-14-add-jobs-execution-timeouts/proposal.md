# Proposal

## Why

A job's `timeout` uses Ruby's `Timeout`, which raises into the job's thread at any point, including
in the middle of a database write or inside an `ensure` block. That can leave connections, locks and
the app's own data half-changed (audit finding 4). A job that hangs in a live process is never
noticed either: heartbeats track processes, not jobs, so the job stays claimed forever and nobody is
told (audit finding 3). River handles both with a cooperative deadline and a rescuer; mankai-jobs
should offer the same without interrupting threads.

## What Changes

- **BREAKING**: `timeout` becomes a cooperative deadline. The runner no longer interrupts a job. A
  job sees the deadline through a new `time_limit:` keyword and through `steps` checkpoints, which raise
  `Mankai::Jobs::JobTimeoutError` once the deadline passes. The error goes through the job's retry
  rules like any other.
- **BREAKING**: `time_limit` joins `envelope` and `steps` as a reserved keyword that job arguments
  can't use.
- A run that finishes after its deadline without checking it keeps its result: the work is done.
- New hung-job detection in the async backend and in SQL workers: a run is *hung* when it is still
  running `hung_grace` seconds (default 60) after its deadline, or `hung_after` seconds (default
  3600) after it started when the job has no `timeout`. Each hung run is reported once: a
  `mankai.jobs.hung` event and the error reporter, with `Mankai::Jobs::JobHungError` and the thread's
  backtrace.
- New SQL backend option `on_hung` (`:report`, the default, or `:restart`). With `:restart`, a
  worker with a hung run records it as failed with `JobHungError` through the job's retry rules, then
  stops gracefully so the supervisor starts a fresh process. No thread is ever killed or interrupted.
- Docs: replace the "last resort" timeout advice with the deadline pattern and the hung-job options.

Out of scope: a default `timeout` for every job, detecting hung jobs in the inline and memory
backends, and claim deadlines stored in the database (detection stays in the process that runs the
job, so no migration is needed).

## Capabilities

### New Capabilities

- `jobs/hung-jobs`: how a backend detects runs that are still going long after their deadline or
  past a threshold, and how it reports them.

### Modified Capabilities

- `jobs/job-definition`: the `timeout` setting becomes a cooperative deadline, and `time_limit` becomes
  a reserved keyword.
- `jobs/resumable-jobs`: checkpoints raise `JobTimeoutError` once the run's deadline has passed.
- `jobs/events`: adds `mankai.jobs.hung`.
- `jobs/built-in-backends`: the async backend accepts `hung_after` and `hung_grace`.
- `jobs-sql/delivery-guarantees`: replaces "Hung jobs aren't detected" with detection and the
  optional restart.
- `jobs-sql/backend-options`: adds `hung_after`, `hung_grace` and `on_hung`.

## Impact

- mankai-jobs: `Runner::Execution` (drop `Timeout`, build the deadline), `Steps#checkpoint!`, a new
  `TimeLimit` value, a run monitor in `Runtime`, `errors.rb` (`JobHungError`), the async backend, the
  event list. Breaking minor release (Break Versioning).
- mankai-jobs-sql: `Processes::Worker` (run monitor, `on_hung: :restart`), `Options`, `Factory`.
  Needs the new mankai-jobs minor, so its gemspec constraint moves with it. No schema change.
- Jobs that relied on `timeout` interrupting blocking code lose that. They should use their
  libraries' timeouts (HTTP, database statement timeouts) and `time_limit.remaining`, with
  `on_hung: :restart` as the safe hard stop.
- mankai-workflows tasks run as jobs, so they get the same deadline; the workflows change decides
  whether to pass it to task bodies.
