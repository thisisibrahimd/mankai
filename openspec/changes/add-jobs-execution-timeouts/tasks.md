# Tasks

## 1. Deadline

- [ ] 1.1 Add `Mankai::Jobs::TimeLimit` (`expires_at`, `remaining`, `expired?`, `check!`) on the monotonic clock, and verify unit specs for a job with and without `timeout`
- [ ] 1.2 Add `time_limit` to `EnvelopeBuilder::RESERVED_ARGUMENTS`, pass `time_limit:` from `Execution#keyword_arguments` when `call` declares it, and verify the enqueue Failure and keyword specs
- [ ] 1.3 Remove `with_timeout` and `require "timeout"` from `Runner::Execution`, keep the `timeout` validation (a positive number), and verify a spec where a job that never checks finishes late and succeeds

## 2. Checkpoints

- [ ] 2.1 Pass the deadline to `Steps`, make `checkpoint!` check `interrupted` first and then `time_limit.check!`, and verify specs for a timed-out import that resumes from its cursor and for a stopping worker that pauses instead

## 3. Run monitor

- [ ] 3.1 Add `JobHungError < JobTimeoutError` to `errors.rb`
- [ ] 3.2 Add `Runtime::RunMonitor` (register and remove runs, a timer, report once per run with `thread.backtrace`) and the `mankai.jobs.hung` event, and verify specs with a fake clock for both thresholds and for a run reported only once
- [ ] 3.3 Register runs from `Runner#call` in an `ensure`, and give the async backend `hung_after` and `hung_grace`, and verify an async backend spec

## 4. SQL workers

- [ ] 4.1 Add `hung_after`, `hung_grace` and `on_hung` to `Options` with validation, and verify option specs including `on_hung: :kill`
- [ ] 4.2 Give `Processes::Worker` a run monitor started in `boot` and stopped in `shutdown`, and verify a worker spec that reports a blocked job
- [ ] 4.3 Implement `on_hung: :restart` (rescue the hung claims with `JobHungError`, then stop gracefully), and verify specs for a retry, a late result that is ignored, and a supervisor that starts a new worker
- [ ] 4.4 Raise mankai-jobs-sql's mankai-jobs constraint to the new minor, and run `bundle install` in the root and demo app

## 5. Documentation and release notes

- [ ] 5.1 Rewrite "Stop jobs that run too long" in `docs/guides/jobs/reliability-and-operations.md` (the deadline, `time_limit.remaining` with an HTTP client, checkpoints) and replace the hung-job paragraph with the new options, and verify with `make docs/build`
- [ ] 5.2 Update the mankai-jobs and mankai-jobs-sql READMEs (settings, reserved keywords, options tables, events) and the "Coming from Active Job" section, and verify with `make docs/build`
- [ ] 5.3 Add changie fragments: mankai-jobs (Changed, breaking: cooperative `timeout`, reserved `time_limit`; Added: hung-job reports) and mankai-jobs-sql (Added: hung-job options), and verify `scripts/changelog-check origin/main`

## 6. Integration

- [ ] 6.1 Run `make lint/all`, `make test/all` and the database matrix (`make db/up && make test/matrix`), and verify all pass
- [ ] 6.2 In the demo app, run a job that sleeps past `hung_after` (set low) with `on_hung: :restart`, and verify one `mankai.jobs.hung` event, a retry, and a new worker process
