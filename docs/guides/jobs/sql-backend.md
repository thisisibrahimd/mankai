# Run jobs on the SQL backend

This guide shows you how to store jobs in your app's database with mankai-jobs-sql, run them in
worker processes, and manage them in production. It's for Hanami developers who can already
[define and enqueue jobs](defining-and-enqueuing.md). Every option, event, and administration method
is listed in the [mankai-jobs-sql reference](../../reference/jobs-sql/index.md).

Use the SQL backend when jobs must survive a restart or run outside the web process. It's also the
only backend that supports priorities, concurrency limits, transactional jobs, finished-job records,
and recurring tasks. Unique jobs work with every backend. Scheduling and retries work with every
backend except `:inline`, which runs each job once, immediately. For a comparison, see
[Backends](../../reference/jobs/index.md#backends).

## Before you begin

- Add `mankai-jobs` and `mankai-jobs-sql` to your `Gemfile` in the `:default` and `:cli` groups, and
  create a base job class. See [Install Mankai](../../get-started/installation.md).
- Use PostgreSQL, MySQL 8 or later, MariaDB 10.6 or later, or SQLite.
- On MySQL or MariaDB, add `fractional_seconds=true` to the database URL before you run the
  migrations. Without it, times are stored in whole seconds, and jobs can run up to a second late.
- On SQLite, set a busy handler on the connection, so that worker threads don't stall while they wait
  for a lock. See [SQLite](../../reference/jobs-sql/index.md#sqlite) in the reference.

## Set up the backend

To store jobs in your database, follow these steps:

1. Configure the backend in `config/providers/queue.rb`. The following provider uses the memory
   backend in tests and the SQL backend everywhere else:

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
            Mankai::Jobs::SQL.backend
          end
      end
    end
    ```

1. Generate the migrations:

    ```bash
    bundle exec hanami jobs install
    ```

    The command writes two migrations into `config/db/migrate/`. Keep their filenames, because the
    command uses them to detect which migrations your app already has.

1. Run the migrations:

    ```bash
    bundle exec hanami db migrate
    ```

1. Start the jobs processes:

    ```bash
    bundle exec hanami jobs start
    ```

    The command starts a supervisor process, which starts the workers that run jobs and a
    dispatcher. If you define recurring tasks, it also starts a scheduler. For what each process
    does, see [How it works](../../reference/jobs-sql/index.md#how-it-works).

1. In another terminal, enqueue a job from `bundle exec hanami console`:

    ```ruby
    Hanami.app["queue.enqueuer"].call("jobs.send_welcome", {user_id: 1})
    ```

    Replace `jobs.send_welcome` and its arguments with one of your jobs.

To confirm that the job ran, check the counts in the console. The SQL backend keeps finished jobs by
default, so `finished` goes up by one:

```ruby
Hanami.app["queue.backend"].counts
# => {ready: 0, scheduled: 0, claimed: 0, blocked: 0, failed: 0, finished: 1}
```

After you upgrade mankai-jobs-sql, run `bundle exec hanami jobs install` again. It adds only the
migrations that your app doesn't have yet.

## Run the jobs processes with your app

Jobs run only while `hanami jobs start` is running. Run it in every environment where your app
enqueues jobs:

- **Development:** Add a `worker` line to `Procfile.dev`, so that `bin/dev` starts it with the web
  server:

    ```text
    web: bundle exec hanami server
    worker: bundle exec hanami jobs start
    ```

- **Production:** Run the same command as its own process, from the same release and environment as
  the web process. See [Deploy to production](../production/deploy.md).

To stop the processes gracefully, send TERM or INT, or press <kbd>Ctrl</kbd>+<kbd>C</kbd>. Running jobs
get `shutdown_timeout` seconds (5 by default) to finish. To stop immediately, send QUIT.

To run only some of the processes, or to start faster, pass options to `start`:

```bash
bundle exec hanami jobs start --only=worker,dispatcher
bundle exec hanami jobs start --prepare
```

For every option, see [CLI](../../reference/jobs/index.md#cli) in the mankai-jobs reference.

## Configure workers and queues

By default, one worker process with 3 threads serves every queue. To give some queues more capacity,
list several kinds of workers. The following configuration runs two processes with 5 threads for the
`realtime` and `default` queues, and one slower-polling process for every queue whose name starts with
`low`:

```ruby
Mankai::Jobs::SQL.backend(
  workers: [
    {queues: ["realtime", "default"], threads: 5, processes: 2},
    {queues: ["low*"], threads: 1, polling_interval: 1}
  ]
)
```

A worker polls its queues in the order listed, then by priority. Make sure that some worker serves
every queue that your jobs use. For example, `MailerJob` uses the `mailers` queue.

Each worker process needs `threads + 2` database connections. Set `max_connections` on the database
URL, and count up to twice that number against the database's connection limit, because polling uses
a second pool by default. See [Connection pool size](../../reference/jobs-sql/index.md#connection-pool-size).

## Pick up new jobs without waiting

On PostgreSQL and SQLite, idle workers don't wait for their next poll: the backend wakes them when a
job becomes ready, and polls only every `fallback_polling_interval` (5 seconds) as a fallback. On
MySQL and MariaDB, workers in other processes find new jobs by polling every `polling_interval`.
On every database, a job enqueued in the same process as a worker wakes that worker at once.

You don't need to configure anything. To change the fallback, or to poll only, for example behind
PgBouncer in transaction pooling mode, set the options:

```ruby
Mankai::Jobs::SQL.backend(
  workers: [{queues: ["*"], fallback_polling_interval: 10}],
  wakeup: :poll # turns wake-ups between processes off
)
```

For how each database does it, see [Wake-ups](../../reference/jobs-sql/index.md#wake-ups).

## Choose what happens inside a transaction

By default, if you enqueue a job inside an open transaction on the same database, the enqueue joins
that transaction. A rollback removes the job, and workers can't see it until the transaction commits.

If you plan to store jobs in a separate database, the enqueue can't join your transaction anymore.
To make the behavior explicit, set `in_transaction`:

```ruby
Mankai::Jobs::SQL.backend(in_transaction: :after_commit)
```

`:after_commit` writes the job after the transaction commits, but the job is lost if the process dies
in between. `:raise` raises an error instead, which helps you find code that depends on either
behavior. For details, see
[Enqueue inside a transaction](../../reference/jobs-sql/index.md#enqueue-inside-a-transaction).

## Clean up finished jobs

The SQL backend keeps finished jobs until you delete them. To delete them automatically, set a
retention per queue. The following configuration keeps `mailers` jobs for an hour and every other
queue's jobs for a week:

```ruby
Mankai::Jobs::SQL.backend(
  retention: {"mailers" => 3600, "*" => 7 * 86_400}
)
```

Dispatchers apply the retention every 10 minutes. A number of seconds covers succeeded and discarded
jobs, and keeps failed jobs. To delete failed jobs too, give the queue a hash with a retention per
state. The following configuration also deletes failed jobs 30 days after they last failed:

```ruby
Mankai::Jobs::SQL.backend(
  retention: {"*" => {succeeded: 7 * 86_400, discarded: 7 * 86_400, failed: 30 * 86_400}}
)
```

States left out of the hash are kept forever. For every rule, see
[Retention per queue](../../reference/jobs-sql/index.md#retention-per-queue).

To delete finished jobs yourself, run the following command. Replace `SECONDS` with the minimum age of
the jobs to delete:

```bash
bundle exec hanami jobs clear --older-than=SECONDS
```

## Retry jobs that failed

Delivery is at least once, so a job can run more than once. If a worker crashes or its host is lost,
the backend handles its running jobs as if they raised `ProcessExitError` or `ProcessPrunedError`.
Jobs with attempts left run again; the others fail. To find and retry failed jobs, follow these
steps:

1. In `bundle exec hanami console`, list the failed jobs:

    ```ruby
    backend = Hanami.app["queue.backend"]
    backend.failed_jobs(limit: 20).map { |job| [job[:uuid], job[:job], job[:error]["class"]] }
    ```

    Each entry shows the job ID, the job key, and the error class.

1. Retry a job by its job ID:

    ```ruby
    backend.retry_failed(JOB_ID)
    ```

    Replace `JOB_ID` with a `:uuid` value from the previous step (a `job_` ULID by default, or a
    UUID for jobs stored with an earlier generator). The method returns the number of jobs that it
    retried.

To hear about lost jobs as they happen, subscribe to the `mankai.jobs.sql.rescue_claims` event. See
[Subscribe to job events](schedule-and-monitor.md#subscribe-to-job-events). For the other
administration methods, such as pausing a queue, see
[Administration API](../../reference/jobs-sql/index.md#administration-api).

## What's next

- [Make jobs reliable](reliability-and-operations.md): retries, unique jobs, concurrency limits, and
  transactional jobs.
- [Schedule and monitor jobs](schedule-and-monitor.md): recurring tasks, middleware, and events.
- [Deploy to production](../production/deploy.md): run the jobs processes in production.
