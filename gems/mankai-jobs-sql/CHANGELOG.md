# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Break Versioning](https://www.taoensso.com/break-versioning).

## [0.2.0]
### Added
- Retention per job state. A queue's `retention` can now be a hash with `succeeded`, `discarded` and `failed` seconds, so failed jobs can be deleted too, counted from their latest failure. A number keeps its meaning (succeeded and discarded jobs; failed jobs kept), a state left out of a hash is kept forever, and an unknown state fails at boot. Succeeded jobs with an unfinished unique period are still kept. New `backend.clear_failed(older_than:, queue:)`; `mankai.jobs.sql.apply_retention` adds `succeeded:`, `discarded:` and `failed:` counts.
- Idle workers wake when jobs become ready instead of waiting for their next poll. On PostgreSQL with the `pg` driver, the transaction that makes jobs ready sends one `NOTIFY` on commit, and each worker process listens on a connection of its own; on a SQLite file, each worker process watches `PRAGMA data_version`. On every database, jobs made ready in the same process wake its workers after commit. While wake-ups work, idle workers poll only every `fallback_polling_interval` (new worker option, default 5 seconds); MySQL and MariaDB keep polling every `polling_interval`. The new `wakeup` option (`:auto` by default) turns wake-ups between processes off with `:poll`. New events: `mankai.jobs.sql.wakeup_lost` and `mankai.jobs.sql.wakeup_restored`.
- Workers report hung runs, set by the new `hung_after` (3600) and `hung_grace` (60) backend options, with the `mankai.jobs.hung` event and a `JobHungError` for the error reporter. With `on_hung: :restart` (default `:report`), a worker with a hung run records that job as failed with `JobHungError` through its retry rules, then stops gracefully so the supervisor starts a new one; the hung run's late result is ignored. Requires mankai-jobs with `Runtime::RunMonitor`.
### Changed
- Jobs of a worker that crashed, was killed or lost its host now go through their retry rules instead of failing outright. Each lost run uses up an attempt: a job with attempts left under `max_attempts`, or a matching `retry_on` rule, is scheduled again with its backoff. A job that fails publishes `mankai.jobs.fail`, reaches the `error_reporter` and runs `after_discard` callbacks. The default `max_attempts` is 1, so jobs that set neither still fail. A new `mankai.jobs.sql.rescue_claims` event reports every rescued job; `mankai.jobs.sql.fail_claims` now counts only those that failed.
### Fixed
- Forked jobs processes no longer inherit open connections to the app's database. With `silence_polling` (the default), the supervisor disconnected only its polling pool before forking, so workers could share the app's connection: on SQLite the sqlite3 gem closed it with a warning, and on PostgreSQL or MySQL several workers could use one socket.
- A unique job with a `period` now blocks duplicates for the whole period even when its finished row would be deleted early. With `preserve_finished = false`, `hanami jobs clear`, `clear_finished` or retention, the row (and with it the key) used to go before the period ended, so a duplicate was accepted. The row is now kept until one period after enqueueing, then the dispatcher frees the key and deletes the row if the job isn't preserved.
- A forked worker could hang at startup when the supervisor forked while its heartbeat or maintenance thread was waiting on the database. The child inherited the connection's held lock, and closing the inherited connection waited for it forever. The supervisor now forks only while its timers are not using the database.

## [0.1.0]

### Added

- SQL backend for mankai-jobs, tested on PostgreSQL 16–19, MySQL 9 and 26, MariaDB 12 and 13, and SQLite.
- Worker, dispatcher, scheduler and supervisor processes, run as forks or threads, with lifecycle hooks.
- Concurrency limits, unique jobs, recorded output, per-job and per-queue retention, and transactional completion.
- Runtime recurring tasks, queue pause and resume, and admin operations (`queues`, `job`, `failed_jobs`, `retry_failed` and more).
- Idempotent, versioned migrations installed by `hanami jobs install`.
- Explanations for missing tables on Hanami's error page (Hanami 3.1+).
- A warning at boot when a SQLite connection would stall other threads while waiting for a lock, with the one-line fix.

### Fixed

- Queue latency is now correct on hosts outside UTC; zone-less SQLite timestamps are read as UTC.
- Every `mankai.jobs.sql.*` event is registered when the backend is built, so you can subscribe to them before they first fire.
- "`retry_failed` and `discard_failed` accept job ids (the UUIDs `job(id)` takes and `failed_jobs` returns as `:uuid`); record ids still work."
