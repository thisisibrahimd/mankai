# Tasks

## 1. Spike: SQLite `data_version` across processes

- [x] 1.1 Write a throwaway script (scratchpad, not committed) where a forked child commits to a SQLite file while the parent reads `PRAGMA data_version` on its own connection, in WAL and rollback-journal modes, including a rolled-back write; record in design.md whether the value changes only on commit in both modes

## 2. Options

- [x] 2.1 Add `wakeup` (`:auto` default, or `:poll`) and per-worker `fallback_polling_interval` (5, at least `polling_interval`) to `Options`, and verify option specs for the defaults, `wakeup: :redis` and a fallback below `polling_interval` (scenarios in `specs/jobs-sql/backend-options`)
- [x] 2.2 Document both options in the mankai-jobs-sql README options tables, and verify with `make docs/build`

## 3. One path to ready

- [x] 3.1 Add `Store#make_ready(records, now)` that inserts ready rows and calls the store's signal once with the distinct queue names; route `dispatch`, `dispatch_limited`, `unblock_next` and `release_claims` through it, and verify a store spec with a recording signal that sees one call per enqueue batch, dispatch, unblock, release and `retry_failed`
- [x] 3.2 Verify `make test/jobs-sql` passes unchanged with the no-op signal (refactor only)

## 4. In-process wake-ups

- [x] 4.1 Implement `Wakeup::Local` (a hub instance owned by the backend and passed to the store and workers, no class-level state; signal via `after_commit` on the writing database) and verify specs: a wake after commit, none after rollback inside an app transaction with `in_transaction: :join`, and a match only for the worker's queues
- [x] 4.2 Add the queue-matching helper shared with `Store#claim` (exact, `prefix*`, `*`, empty payload means any), and verify table-driven specs

## 5. Worker integration

- [x] 5.1 Give `Processes::Worker` a listener: start it in `boot`, stop it in `shutdown`, wake the `Runtime::Sleeper` on matching queues, and return `fallback_polling_interval` from `poll` only while the listener is healthy and cross-process; verify specs with a fake listener for both intervals and for a wake-up that ends a sleep early
- [x] 5.2 Have `Factory` build the listener and signal from the database type and `wakeup`, always adding `Local`, and verify factory specs for SQLite, PostgreSQL with and without the `pg` adapter (warning logged), MySQL and `wakeup: :poll`
- [x] 5.3 Verify an async-mode spec on SQLite where a running job enqueues another job and an idle worker thread claims it well before `polling_interval` (set to 5 s in the spec)

## 6. SQLite watcher

- [x] 6.1 Implement `Wakeup::DataVersion` on a dedicated single connection opened after fork, polling every 50 ms, waking for all queues on change, and verify a spec where another connection's commit wakes the worker and an idle database causes no claim queries until the fallback poll
- [x] 6.2 Publish `wakeup_lost`/`wakeup_restored` with `mechanism: :data_version` when the watcher's connection fails and recovers, register both events in `Database::EVENTS`, and verify specs and the event list spec in `backend_features_spec.rb`

## 7. PostgreSQL listener

- [x] 7.1 Implement the `Wakeup::Notify` signal (`pg_notify` on `"#{table_prefix}ready"`, sorted queue payload, empty when over 7,000 bytes) and verify on PostgreSQL that one `call_many` of 1000 jobs sends one notification and a rollback sends none
- [x] 7.2 Implement the listener thread (dedicated connection, `Database#listen` with a 1 s timeout, reconnect with 1–30 s backoff, `wakeup_lost`/`wakeup_restored` with `mechanism: :notify`) and verify specs for wake-up latency from another process, a killed listener backend (`pg_terminate_backend`) and recovery
- [ ] 7.3 Run the new specs in the matrix (`make db/up && make test/matrix`) and verify they pass on every PostgreSQL version and are skipped on MySQL and MariaDB

## 8. Documentation and release notes

- [x] 8.1 Document wake-ups in the mankai-jobs-sql README (per-database table, fallback polling, extra connection per worker, the `NOTIFY` commit-lock trade-off, events), and verify with `make docs/build`
- [x] 8.2 Add a PgBouncer note and `wakeup: :poll` to `docs/guides/production/deploy.md` and a short section to `docs/guides/jobs/sql-backend.md`, and verify with `make docs/build`
- [x] 8.3 Add a changie fragment (Added) for mankai-jobs-sql with `make changie/new GEM_NAME=mankai-jobs-sql`, and verify `scripts/changelog-check origin/main`

## 9. Integration

- [ ] 9.1 Run `make lint/all` and `make test/all`, and verify both pass
- [ ] 9.2 In the demo app on PostgreSQL, run `hanami jobs start` and enqueue from the console; verify the job starts in well under 100 ms and that `pg_stat_statements` (or the SQL log with `silence_polling: false`) shows no claim queries while idle between fallback polls

## Workflow follow-up

- Archive the change from its worktree after review, then merge it with `wt merge`.
