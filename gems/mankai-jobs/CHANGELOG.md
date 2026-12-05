# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Break Versioning](https://www.taoensso.com/break-versioning).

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
