<img src="../../assets/logo/mankai-logo.svg" alt="Mankai" width="72">

# mankai-jobs-sql

The SQL backend for [mankai-jobs](https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-jobs). It stores jobs in your database and runs them with worker, dispatcher and scheduler processes.

| Database | Tested on | Notes |
|---|---|---|
| PostgreSQL 9.5+ | 16.16, 17.12, 18.7, 19.0 | |
| MySQL 8+ | 9.7.4, 26.10.0 | claims use `FOR UPDATE SKIP LOCKED`; connect with `fractional_seconds=true` |
| MariaDB 10.6+ | 12.3.4, 13.1.2 | as MySQL |
| SQLite | 3 | writes are serialized, which is fine for small apps |

**MySQL and MariaDB:** add `fractional_seconds=true` to the database URL (for example `mysql2://.../app?fractional_seconds=true`), before running the migrations. Without it, Sequel stores whole seconds, so a job due "in 0.2 seconds" can run up to a second off, and mankai-jobs logs a warning at boot. If the migrations already ran without it, add it to the URL, then copy `add_mankai_jobs_controls` into a new migration (with a new timestamp) and migrate. It's idempotent, and with the option on it upgrades the time columns to microseconds.

**SQLite:** by default, a SQLite connection waiting for a lock holds Ruby's global lock, so every other thread in the process stops for up to 5 seconds, including the one holding the lock. Worker threads then stall, and can fail with "database is locked". Tell the connection to wait without blocking other threads:

```ruby
# config/providers/db.rb
Hanami.app.configure_provider :db do
  config.gateway :default do |gw|
    gw.connection_options after_connect: ->(conn) { conn.busy_handler_timeout = 5000 }
  end
end
```

mankai-jobs leaves your connection as it is and logs a warning at boot until it has an `after_connect`. The extra polling connections it opens itself (`silence_polling`) are set up this way already.

## Install

```ruby
# config/providers/queue.rb
require "mankai/jobs"
require "mankai/jobs/sql"

Hanami.app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure do |config|
    config.backend =
      if Hanami.env?(:test)
        :memory
      else
        Mankai::Jobs::SQL.backend(
          workers: [
            {queues: ["realtime", "default"], threads: 5, processes: 2},
            {queues: ["low*"], threads: 1, polling_interval: 1}
          ]
        )
      end
  end
end
```

Then install the tables and start the processes:

```bash
bundle exec hanami jobs install
```

```bash
bundle exec hanami db migrate
```

```bash
bundle exec hanami jobs start
```

- `install` writes the migrations the app doesn't have yet, into `config/db/migrate/`:
  - `<timestamp>_create_mankai_jobs_tables.rb`
  - `<timestamp>_add_mankai_jobs_controls.rb`, which adds unique keys, recorded output, per-job retention, and an index for per-queue cleanup

  It recognises them by these names, so keep the names if you edit the files. With a custom `table_prefix:`, pass the same prefix: `hanami jobs install --table-prefix=queue_`.
- `start` runs the supervisor, workers, dispatcher and, if there are recurring tasks, a scheduler. **Jobs run only while it's running**, so run it next to your web server in every environment that uses this backend. With `bin/dev`, add it to `Procfile.dev`:

  ```text
  web: bundle exec hanami server
  worker: bundle exec hanami jobs start
  ```

  In production, run it as its own process (a `worker:` line in a `Procfile`, a systemd unit, or a container), from the same release and environment as the web process.

**After upgrading the gem, run `hanami jobs install` again.** It adds only the new migrations, and does nothing when there are none. Until the second migration has run, jobs that don't use the new features keep working.

**The migrations are idempotent.** They create only tables, columns and indexes that don't exist yet, and their rollbacks only drop what does exist. So running them twice, or having two copies of a file, does no harm; `install` points out duplicate copies. Rolling back any copy of the create migration drops the tables.

The migrations are yours to edit. Put your own schema changes in regular migrations.

In development on Hanami 3.1+, an error page caused by missing jobs tables explains the problem and offers to install and run the migration.

## Options

| Option | Default | |
|---|---|---|
| `gateway` | `"db.gateway"` | a container key (use `"db.gateways.jobs"` for a separate database), a ROM gateway, or a `Sequel::Database` |
| `table_prefix` | `"jobs_"` | prefix for the tables; install the migrations with the same `--table-prefix` |
| `preserve_finished` | `true` | keep finished jobs (clear them with `hanami jobs clear` or `backend.clear_finished`) |
| `in_transaction` | `:join` | what happens when you enqueue inside an open transaction on the same database (see below) |
| `workers` | `[{queues: ["*"], threads: 3, processes: 1, polling_interval: 0.1}]` | one entry per kind of worker: the queues it serves, in order (exact names, `prefix*` or `*`), its threads, how many processes run it, and seconds between polls when idle |
| `dispatchers` | `[{polling_interval: 1, batch_size: 500, concurrency_maintenance_interval: 600}]` | seconds between polls, how many due jobs to move per poll, and seconds between concurrency maintenance passes |
| `scheduler` | `true` | run a scheduler when there are recurring tasks |
| `dynamic_recurring_tasks` | `false` | also run tasks added at runtime (see [Admin](#admin)) |
| `recurring_reload_interval` | `5` | seconds between checks for changed runtime tasks |
| `heartbeat_interval` | `60` | seconds |
| `alive_threshold` | `300` | seconds without a heartbeat before a process is pruned |
| `shutdown_timeout` | `5` | seconds running jobs get to finish on TERM |
| `fork_boot_timeout` | `300` | seconds a forked process may take to register before it's killed and replaced |
| `silence_polling` | `true` | processes poll through a second connection pool of the same size, without the app's SQL logging. A process can then hold up to twice the pool's connections; set it to `false` if the database's connection limit is tight |
| `retention` | `{}` | seconds to keep finished jobs, per queue (see below) |
| `retention_interval` | `600` | seconds between dispatchers' retention passes |
| `hooks` | `{}` | lifecycle hooks (see below) |

### Retention per queue

Dispatchers delete finished jobs once they're older than their queue's retention:

```ruby
Mankai::Jobs::SQL.backend(
  retention: {
    "mailers" => 3600,    # an hour
    "audit" => nil,       # forever
    "*" => 7 * 86_400     # every other queue: a week
  }
)
```

- **Unlisted queues:** without `"*"`, they're kept forever.
- **Failed jobs:** they're never deleted by retention.
- **One job at a time:** a job's `config.preserve_finished = false` deletes it as soon as it finishes.
- **Doing it by hand:** use `hanami jobs clear --older-than=SECONDS --queue=NAME`, or `backend.clear_finished(older_than:, queue:)`.

### Hooks

Each hook is a callable (or an array of them) called with the process, inside that process:

```ruby
Mankai::Jobs::SQL.backend(
  hooks: {
    worker_start: ->(process) { Metrics.reconnect },
    worker_stop: ->(process) { Metrics.flush }
  }
)
```

The hooks are `supervisor_start`, `supervisor_stop`, `worker_start`, `worker_stop`, `dispatcher_start`, `dispatcher_stop`, `scheduler_start` and `scheduler_stop`. An error in a hook is logged, and the process carries on.

## How it works

Each job has a row in `jobs_records`. Its state is the execution table it currently sits in:

```
enqueue ─► scheduled ─(due)─► ready ─(claim)─► claimed ─► finished_at set
              ▲                 ▲                 │
              │                 │                 ├─(retry)──► scheduled
              │             blocked ◄─(no slot)   └─(failed)─► failed
```

Moving a job is a delete plus an insert in one transaction. That keeps `jobs_ready`, the table workers poll, small and index-only. The envelope's `metadata` (retry counts per rule, step progress, locale) is stored with the record.

- **Workers** claim up to their free thread count with `SELECT … FOR UPDATE SKIP LOCKED`. Queues are polled in the order listed, then by priority (lower first). Use exact names, `prefix*` or `*`. A worker on `*` alone takes the lowest priority across all queues.
- **Dispatchers** move due scheduled jobs (including retries) to ready. They also run concurrency maintenance, which expires semaphores and unblocks waiting jobs.
- **Schedulers** enqueue recurring tasks. A unique `(task_key, run_at)` row makes sure each run is enqueued once, even with several schedulers.
- **The supervisor** forks or threads the processes and replaces any that exit. When a process dies, the supervisor fails the jobs it left behind.
  - Signals: TERM and INT stop gracefully; QUIT stops immediately.
  - Children watch the supervisor's pid, and stop if it goes away.

## Unique jobs, output and transactional jobs

These are job settings; see [Job settings](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-jobs/README.md#job-settings). How this backend handles them:

- **Unique jobs:** each key is held by a unique index on `jobs_records.unique_key`.
  - A duplicate fails its insert inside a savepoint, so it never aborts the caller's transaction.
  - The key is cleared when the job succeeds (unless it has a `period`), fails, or is discarded.
  - Retrying a failed job by hand doesn't restore its key.
- **Recorded output:** stored as JSON in `jobs_records.output`, and read with `backend.job(id)[:output]`.
  - Output over about 60 KB is dropped, with a `mankai.jobs.sql.output_dropped` event.
  - A job deleted when it finishes (`preserve_finished = false`, or retention) takes its output with it.
- **Transactional jobs:** a worker runs the job inside a transaction on the app's own connection (the one the job's repositories use), and marks it finished in that same transaction.
  - **If it succeeds,** its writes and its completion commit together, so a crash can no longer leave the work done but the job unfinished.
  - **If it fails, or its claim was taken away,** its writes roll back, and the failure is recorded afterwards.
  - Jobs it enqueues join that transaction (with the default `in_transaction: :join`).
  - The transaction stays open for the whole run, so keep these jobs short. On SQLite, a run holds the database's write lock.

## Delivery guarantees and gotchas

- **Delivery is at least once, so make jobs idempotent.** What happens to an in-flight job depends on how its process stopped:
  - **Stopped on purpose** (TERM/INT past `shutdown_timeout`, or QUIT): the job goes back to ready and runs again. A resumable job pauses at its next checkpoint instead, without using up an attempt.
  - **A worker crashes or gets `kill -9`:** recorded as failed with `ProcessExitError`.
  - **The supervisor is killed:** its children finish their running jobs, deregister and exit.
  - **Lost host:** recorded as failed with `ProcessPrunedError` once heartbeats stop.

  The job's own code never sees these errors, and the job's `retry_on` rules and `max_attempts` don't apply to them: the job goes straight to failed. No `mankai.jobs.fail` event is published and the `error_reporter` isn't called; subscribe to `mankai.jobs.sql.fail_claims` to hear about them. Recover them with `backend.retry_failed(id)` (see [Admin](#admin)).
- **A stuck job on a live process is never recovered.** Heartbeats are per process, so add timeouts inside such jobs.
- **Enqueuing inside your own transaction** on the same database **joins** it by default: a rollback drops the job, and the job is invisible until commit. This silently changes if you move jobs to another database. Choose explicitly:
  - `in_transaction: :after_commit`: write after commit; the job is lost if the process dies in between.
  - `in_transaction: :raise`: forbid enqueuing inside a transaction, to find any code that relies on either behaviour.
- **Concurrency `duration` is a safety net, not a timeout.** If a job runs longer, another job with the same key may start. Limits guarantee no overlap, but not order. Limited jobs are also enqueued one at a time, so bulk enqueue loses its batching for them.
- **Queue order beats priority.** Use one or the other.
- **`prefix*` costs an extra `DISTINCT` query per poll**, and so does `*` once any queue is paused. Exact queue names and `*` with no paused queues are cheapest.
- **Pool size:** each worker process needs `threads + 2` connections. Set `max_connections` on the database URL; a warning is logged if the pool is too small. With `silence_polling` (the default), polling uses a second pool of the same size, so count up to twice that against the database's connection limit.
- **MySQL and MariaDB:**
  - Transactions use `READ COMMITTED`, to avoid most gap-lock deadlocks between enqueue and claim.
  - Concurrency slots are created with an atomic "insert if absent", and unique jobs are inserted in key order.
  - Any remaining deadlock is retried, up to 5 times, because the database rolled the whole transaction back. This doesn't happen inside your own open transaction (with `in_transaction: :join`): only you can retry that, and the enqueue returns `Failure[:backend_error, error]`.
- **Error details:** they are truncated to about 60 KB.
- **Times** are stored in UTC and compared with the app clock, so keep hosts' clocks in sync.
- **Booting:** `hanami jobs start` boots the app before forking, so children share its memory. Use `--prepare` for faster starts.

## Admin

```ruby
backend = Hanami.app["queue.backend"]

backend.counts                      # => {ready:, scheduled:, claimed:, blocked:, failed:, finished:}
backend.queues                      # => [{name:, size:, latency:, paused:}, ...]
backend.pause("mailers"); backend.resume("mailers")
backend.clear_queue("low")          # delete a queue's ready jobs

backend.job(id)                     # => {id:, job:, queue:, state:, attempts:, args:, output:, error:, ...}
backend.failed_jobs(limit: 20)      # => [{id: 42, uuid: "8f1c…", job:, queue:, attempts:, error: {...}, ...}, ...]
backend.retry_failed(id1, id2)      # => how many were retried
backend.discard_failed(id1)         # => how many were deleted
backend.clear_finished(older_than: Time.now.utc - 86_400)
backend.clear_finished(older_than: Time.now.utc - 3600, queue: "mailers")
backend.apply_retention             # what dispatchers do every retention_interval

# Recurring tasks added without a deploy (needs dynamic_recurring_tasks: true)
backend.schedule_recurring("nightly_report", job: "jobs.report", schedule: "every day at 2am", args: {kind: "nightly"})
backend.unschedule_recurring("nightly_report")
```

**Job ids.** `id` is the job's id: the `envelope.id` that enqueuing returns, the `:id` of `backend.job(id)`, and the `:uuid` of each `failed_jobs` row. (A `failed_jobs` row's `:id` is the database row id; `retry_failed` and `discard_failed` accept it too.) For example, to retry every failed import:

```ruby
ids = backend.failed_jobs(limit: 1000).select { |job| job[:job] == "jobs.import" }.map { |job| job[:uuid] }
backend.retry_failed(ids)
```

- **Retrying** puts a failed job back on its queue as if newly enqueued. It keeps its attempt count, so a job that used up `max_attempts` fails again after one more error. A unique job's key isn't restored.
- **Discarding** deletes the job.
- Ids that don't name a failed job are skipped.

Runtime tasks are validated like configured ones. If a runtime task has the same key as a configured one, the configured task wins.

## Events

These events are published on the app's notifications bus, alongside the [core events](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-jobs/README.md#events). They're registered when the `queue` provider starts, so subscribe as the core events section shows, in the provider's `after(:start)`:

| Event | When | Payload |
|---|---|---|
| `mankai.jobs.sql.claim` | a worker claims jobs | `process_id:, size:` |
| `mankai.jobs.sql.release_claims` | jobs go back to ready | `process_id:, size:` |
| `mankai.jobs.sql.fail_claims` | a dead process's jobs are failed | `size:, error:` (the error class name) |
| `mankai.jobs.sql.dispatch_scheduled` | due jobs move to ready | `size:` |
| `mankai.jobs.sql.prune_processes` | processes without heartbeats are pruned | `size:` |
| `mankai.jobs.sql.enqueue_recurring` | a scheduler enqueues a recurring run | `task:, run_at:, enqueued:` (`false` if another scheduler already had) |
| `mankai.jobs.sql.apply_retention` | finished jobs past their retention are deleted | `size:` |
| `mankai.jobs.sql.output_dropped` | a job's output was too large to store | `job:, id:, bytes:` |

## Tests

```bash
bundle exec rspec
```

```bash
DATABASE_URL=postgres:///mankai_jobs_test bundle exec rspec
```

The first command runs the specs on SQLite. For MySQL or MariaDB, use a `trilogy://root@127.0.0.1:3306/mankai_jobs_test` URL (the specs add `fractional_seconds=true`).
