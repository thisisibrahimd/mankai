# Proposal

## Why

SQL workers find new jobs only by polling: each worker process queries its queues every 0.1 seconds
by default, whether or not anything was enqueued. That puts a steady load on an idle database, and
raising the interval to lower the load delays every job by up to the interval. River and other
PostgreSQL queues wake workers with `LISTEN`/`NOTIFY` and keep polling only as a fallback.
mankai-workflows needs this too: its design counts about 200 ms of polling latency per activity.

## What Changes

- Workers wake as soon as a job becomes ready, instead of waiting for their next poll, through a
  *wake-up mechanism* chosen per database:
  - **PostgreSQL:** `NOTIFY` when a job becomes ready, sent once per transaction and delivered on
    commit. Each worker process listens on its own connection.
  - **SQLite:** each worker process watches `PRAGMA data_version`, which changes whenever another
    connection commits, and claims only when it changes.
  - **MySQL and MariaDB:** no mechanism across processes; workers keep polling.
  - **Every database:** a job made ready in the same process as a worker (threaded mode, a job that
    enqueues another, tests) wakes that worker directly after commit.
- Every path that makes a job ready wakes workers: enqueue, due scheduled jobs and retries,
  unblocked concurrency-limited jobs, released claims, and manual retries.
- Polling stays as the fallback. While a worker's wake-up mechanism is working, it polls every
  `fallback_polling_interval` seconds (5 by default) instead of `polling_interval`. When the
  mechanism fails, the worker goes back to `polling_interval` until it recovers.
- A new `wakeup` backend option: `:auto` (default) picks the mechanism for the database, and `:poll`
  turns wake-ups off, for example behind PgBouncer in transaction pooling mode, where `LISTEN` doesn't
  work.
- New events report when a worker's wake-up mechanism is lost and restored.
- Nothing changes for apps that don't set the new options, except lower latency and fewer idle
  queries. No migration is needed.

Out of scope: waking dispatchers when a scheduled job becomes due (they keep polling every
`polling_interval`), a Redis or other external channel for MySQL and MariaDB, and detecting jobs
that hang in a live process.

## Capabilities

### New Capabilities

- `jobs-sql/wakeup`: how workers learn that jobs are ready without waiting for a poll, per
  database, and how polling remains the fallback.

### Modified Capabilities

- `jobs-sql/backend-options`: adds the `wakeup` option and the per-worker `fallback_polling_interval`
  option.
- `jobs-sql/events`: adds the `wakeup_lost` and `wakeup_restored` events.

## Impact

- `mankai-jobs-sql`:
  - `Store`: one internal method makes jobs ready and records the queues to wake. It sends `NOTIFY`
    on PostgreSQL and wakes local workers after commit.
  - New notifier classes (PostgreSQL listener, SQLite `data_version` watcher, in-process registry,
    no-op), chosen by `Factory` from the database type and the `wakeup` option.
  - `Processes::Worker`: wakes its `Runtime::Sleeper` when notified, and chooses its polling
    interval from the notifier's health.
  - `Options`: the new options and their validation.
- Connections: on PostgreSQL and SQLite, each worker process opens one extra connection, outside the
  pool, for its listener or watcher.
- PostgreSQL wake-ups need the `pg` adapter, which Sequel's `listen` uses. Other PostgreSQL
  adapters fall back to polling, with a warning.
- Docs: the mankai-jobs-sql README (options, events, delivery), the SQL backend guide and the
  production deploy guide (PgBouncer).
- Release: a minor release of mankai-jobs-sql. mankai-jobs is unchanged.
