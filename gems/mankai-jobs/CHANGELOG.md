# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Break Versioning](https://www.taoensso.com/break-versioning).

## [0.2.0]
### Added
- `Runner#recover(envelope, error)` decides the outcome of a run lost with its process, through the job's retry rules, without running the job. `ProcessExitError`, `ProcessPrunedError` and `ProcessMissingError` now inherit from a new `Mankai::Jobs::WorkerLostError`, so `retry_on Mankai::Jobs::WorkerLostError` matches all three.
- The async backend reports hung runs: a run still going `hung_grace` seconds (default 60) past its timeout, or `hung_after` seconds (default 3600, `nil` turns it off) after it started when its job has no timeout. Each is reported once, with a new `mankai.jobs.hung` event (`envelope:`, `running_for:`, `time_limit:`, `backtrace:`) and a `Mankai::Jobs::JobHungError`, a `JobTimeoutError`, for the error reporter, carrying the stuck thread's backtrace. The run is never interrupted. Other backends can do the same with `Runtime::RunMonitor`, passed to `Runner#call` as `monitor:`.
### Changed
- Breaking: runs that a `retry_on` rule retried no longer count toward `max_attempts`, which now counts only runs that no rule matched (the envelope's `attempts` minus the counts its rules keep under `metadata["retries"]`). `Envelope#attempts` still counts every run. Jobs already waiting to retry when you upgrade are counted the same way, so they may get more retries for unmatched errors than before, never fewer.
- Breaking: `discard_on` and `retry_on` rules are now checked as one list in the order they're declared, a subclass's rules before the rules it inherits, and the first rule that matches wins. Before, every `discard_on` rule was checked before any `retry_on` rule, and inherited rules before a subclass's own. A job that declares a `retry_on` rule before a `discard_on` rule matching the same error now retries instead of discarding: move the `discard_on` rule above it to keep the old behaviour.
- Breaking: the `timeout` setting no longer interrupts a job with Ruby's `Timeout`, which could stop it anywhere, such as inside a transaction or an `ensure` block. Each run now gets a `Mankai::Jobs::TimeLimit`: a job that declares a `time_limit:` keyword receives it, reads `time_limit.remaining` to pass to the libraries it calls, and calls `time_limit.check!`, which raises `JobTimeoutError` once the time is up. Resumable checkpoints check it too, after saving progress; a stopping worker still pauses the job first. A job that never checks runs past its timeout, and its result counts. `time_limit` is now a reserved name, so enqueuing a job with an argument of that name returns `Failure[:invalid_args, {time_limit: ["is reserved"]}]`.
### Fixed
- The inline, memory and async backends now forget the unique key of a succeeded job with a `period` once that period ends. Long-running processes used to keep one key per period forever. The inline backend accepts a `clock:` like the others.
- `Enqueuer#call` and `#call_many` return a Result as documented when callbacks raise. An error in a `before_enqueue` callback or enqueue middleware returns `Failure[:callback_error, exception]`. An error in an `after_enqueue` callback, which runs after the job is stored, is logged and passed to the `error_reporter` with `status: :enqueued` instead of raising, so callers no longer retry and enqueue the job twice. The `error_reporter` now always receives an exception: returned Failures and invalid arguments arrive as a `Mankai::Jobs::JobFailedError` instead of an `ErrorInfo`.

## [0.1.0]

### Added

- Jobs as container components (`app/jobs/` → `"jobs.<name>"`), with settings, a dry-schema argument contract, and `Mankai::Jobs::Performable` to make other objects (such as operations) runnable as jobs.
- `Enqueuer` returning a `Result`, with `call_many`, scheduling (`at:`, `wait:`), and enqueue middleware.
- Per-error `retry_on` and `discard_on` rules, backoff strategies with jitter, `retry_later`, `discard`, and `snooze` (runs again later without using up an attempt).
- Callbacks: `before`, `after`, `around`, `after_discard`, `before_enqueue` and `after_enqueue`.
- Resumable jobs with steps and cursors.
- Unique jobs, job timeouts, recorded output, per-job `preserve_finished`, and transactional completion (for backends that support it).
- Opt-in argument serializers, structured and tagged logging, locale capture, and a mailer delivery job.
- Recurring tasks, events on the app's notifications bus, and an error reporter.
- Memory, inline and async backends, and a contract for adapter gems.
- A dry-system provider source for Hanami apps and slices, `hanami jobs` CLI commands, and code reloading in workers on Hanami 3.1+.
- RSpec matchers and Minitest assertions.

### Fixed

- Recurring schedules now default to UTC instead of the host time zone; schedules with an explicit zone keep it.
- The `mankai.jobs.snooze` event is registered when the provider starts, like the other job events, so you can subscribe to it before it first fires.
