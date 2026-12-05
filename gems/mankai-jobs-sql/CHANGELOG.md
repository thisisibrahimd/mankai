# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Break Versioning](https://www.taoensso.com/break-versioning).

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
