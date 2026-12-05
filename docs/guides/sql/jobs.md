# Jobs SQL

`mankai-jobs-sql` stores jobs in your database and runs them in worker processes. Use it when jobs
must survive a restart or run outside the web process, or when you need priorities, concurrency
limits, transactional jobs, finished-job records or recurring tasks. Retries, scheduling and unique
jobs work with every backend.

## Install the tables

```bash
bundle exec hanami jobs install
bundle exec hanami db migrate
```

`install` writes the migrations the app doesn't have yet:
`<timestamp>_create_mankai_jobs_tables.rb` and `<timestamp>_add_mankai_jobs_controls.rb`. It
recognises them by these names, so keep the names. Run it again after upgrading the gem; it adds only
the new migrations and does nothing when there are none. For a custom `table_prefix:`, pass the same
prefix: `hanami jobs install --table-prefix=queue_`.

The migrations are idempotent: they create only missing tables, columns and indexes, and their
rollbacks drop only what exists. The files belong to your app, so put your own schema changes in
regular migrations.

## Configure the backend

```ruby
# config/providers/queue.rb
require "mankai/jobs"
require "mankai/jobs/sql"

Hanami.app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure do |config|
    config.backend = Hanami.env?(:test) ? :memory : Mankai::Jobs::SQL.backend(
      workers: [
        {queues: ["realtime", "default"], threads: 5, processes: 2},
        {queues: ["low*"], threads: 1, polling_interval: 1}
      ],
      retention: {"mailers" => 3600, "*" => 7 * 86_400}
    )
  end
end
```

The main options:

| Option | Default | Purpose |
|---|---|---|
| `gateway` | `"db.gateway"` | A container key, ROM gateway or Sequel database |
| `table_prefix` | `"jobs_"` | Prefix for the tables |
| `preserve_finished` | `true` | Keep finished jobs until cleared or retention deletes them |
| `in_transaction` | `:join` | What enqueuing inside an open transaction does |
| `workers` | one worker, all queues, 3 threads | Queue, thread and process layout |
| `dispatchers` | one, poll every second | Move due jobs to ready |
| `scheduler` | `true` | Run a scheduler when recurring tasks exist |
| `retention` | `{}` | Seconds to keep finished jobs per queue |
| `hooks` | `{}` | Process lifecycle callbacks |

The full table is in the [Jobs SQL reference](../../jobs-sql/index.md#options).

## The process model

```text
supervisor
  ├─ worker(s)       claim and run jobs
  ├─ dispatcher(s)   move due jobs to ready, maintain concurrency, apply retention
  └─ scheduler       enqueue recurring tasks
```

- Workers claim jobs with `SELECT … FOR UPDATE SKIP LOCKED`, up to their free thread count.
- Dispatchers move scheduled jobs, including retries, to ready.
- Schedulers enqueue recurring tasks; a unique `(task_key, run_at)` row prevents double enqueues.
- The supervisor forks or threads the processes and replaces any that exit. When a process dies, the
  supervisor fails the jobs it left behind.

Start everything with:

```bash
bundle exec hanami jobs start
```

Jobs run only while this command runs, so run it wherever the app enqueues jobs. In development, add
it to `Procfile.dev` so `bin/dev` starts it with the web server:

```text
web: bundle exec hanami server
worker: bundle exec hanami jobs start
```

In production, run it as its own process from the same release and environment as the web process.

`start` boots the app before forking, so children share its memory. `--prepare` loads lazily for a
faster start. `--only=worker,dispatcher` runs a subset. The
[CLI reference](../../jobs/index.md#cli) lists every option.

Signals: TERM and INT stop gracefully; QUIT stops immediately. Children stop if the supervisor goes
away.

## Delivery guarantees

Delivery is at least once. A job can run again after a crash or a deliberate restart, so make jobs
idempotent.

| Stop | Result |
|---|---|
| TERM or INT after `shutdown_timeout`, or QUIT | Job goes back to ready and runs again |
| Worker crash or `kill -9` | Recorded as failed with `ProcessExitError` |
| Supervisor killed | Children finish running jobs, deregister and exit |
| Host lost | Recorded as failed with `ProcessPrunedError` after heartbeats stop |

Jobs failed this way skip the job's `retry_on` rules and `max_attempts`, and don't publish
`mankai.jobs.fail`; listen for `mankai.jobs.sql.fail_claims` instead. Recover them with
`backend.retry_failed(id)` (see [Admin](#admin)). A stuck job on a live process is never recovered
automatically; add timeouts inside such jobs.

## Enqueuing inside a transaction

By default, enqueuing on the same database joins the open transaction. A rollback drops the job, and
the job is invisible until commit. Choose explicitly:

```ruby
Mankai::Jobs::SQL.backend(
  in_transaction: :after_commit # or :join (default), :raise
)
```

`:after_commit` writes after commit; the job is lost if the process dies in between. `:raise` finds
code that relies on either behaviour.

## Retention

Dispatchers delete finished jobs older than their queue's retention:

```ruby
retention: {
  "mailers" => 3600,    # an hour
  "audit" => nil,       # forever
  "*" => 7 * 86_400     # every other queue: a week
}
```

- Unlisted queues are kept forever without `"*"`.
- Failed jobs are never deleted by retention.
- A job's `config.preserve_finished = false` deletes it as soon as it finishes.
- Clear by hand with `hanami jobs clear --older-than=SECONDS --queue=NAME`, or
  `backend.clear_finished(older_than:, queue:)`.

## Hooks

Hooks are callables called with the process, inside that process:

```ruby
hooks: {
  worker_start: ->(process) { Metrics.reconnect },
  worker_stop: ->(process) { Metrics.flush }
}
```

Available hooks: `supervisor_start`, `supervisor_stop`, `worker_start`, `worker_stop`,
`dispatcher_start`, `dispatcher_stop`, `scheduler_start`, `scheduler_stop`. An error in a hook is
logged and the process continues.

## Admin

```ruby
backend = Hanami.app["queue.backend"]

backend.counts                      # => {ready:, scheduled:, claimed:, blocked:, failed:, finished:}
backend.queues                      # => [{name:, size:, latency:, paused:}, ...]
backend.pause("mailers")
backend.resume("mailers")
backend.clear_queue("low")

backend.job(id)                     # one job, whatever its state
backend.failed_jobs(limit: 20)      # failed jobs, newest first, with :uuid and a parsed :error
backend.retry_failed(id1, id2)      # returns how many were retried
backend.discard_failed(id1)         # returns how many were deleted
backend.clear_finished(older_than: Time.now.utc - 86_400)

backend.schedule_recurring("nightly_report", job: "jobs.report", schedule: "every day at 2am")
backend.unschedule_recurring("nightly_report")
```

`id` is the job's id: `envelope.id` from the enqueue result, or `:uuid` in a `failed_jobs` row. To
retry the failed jobs of one kind:

```ruby
ids = backend.failed_jobs(limit: 1000).select { |job| job[:job] == "jobs.import" }.map { |job| job[:uuid] }
backend.retry_failed(ids)
```

A retried job goes back on its queue and keeps its attempt count, so a job that used up its
`max_attempts` fails again after one more error.

Runtime recurring tasks need `dynamic_recurring_tasks: true`. If a runtime task has the same key as a
configured one, the configured task wins.

## Database notes

**MySQL and MariaDB:** add `fractional_seconds=true` to the URL before running the migrations. Without
it, Sequel stores whole seconds, and jobs due in under a second can run up to a second late. The gem
logs a warning at boot.

**SQLite:** by default, a connection waiting for a lock holds Ruby's global lock. Set a busy handler
so worker threads don't stall:

```ruby
# config/providers/db.rb
Hanami.app.configure_provider :db do
  config.gateway :default do |gw|
    gw.connection_options after_connect: ->(conn) { conn.busy_handler_timeout = 5000 }
  end
end
```

**Pool size:** each worker process needs `threads + 2` connections. Set `max_connections` on the
database URL; a warning is logged if the pool is too small. With `silence_polling` (the default),
processes poll through a second pool of the same size, so count up to twice that against the
database's connection limit.

## Events

The SQL backend publishes `mankai.jobs.sql.claim`, `release_claims`, `fail_claims`,
`dispatch_scheduled`, `prune_processes`, `enqueue_recurring`, `apply_retention` and
`output_dropped`, in addition to the core job events. Like the core events, they're registered when
the `queue` provider starts, so subscribe in its `after(:start)` callback:

```ruby
# config/providers/queue.rb
Hanami.app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure do |config|
    # ...
  end

  after(:start) do
    target["notifications"].subscribe(:"mankai.jobs.sql.fail_claims") do |event|
      target["logger"].warn("#{event[:size]} jobs failed with #{event[:error]}")
    end
  end
end
```

The payloads are listed in the [Jobs SQL reference](../../jobs-sql/index.md#events).

## Next

- [Reliability and operations](../jobs/reliability-and-operations.md): retries, uniqueness and
  workers.
- [Jobs SQL reference](../../jobs-sql/index.md): every option and guarantee.
- [Testing jobs](../jobs/testing.md): exercise jobs without a worker.
