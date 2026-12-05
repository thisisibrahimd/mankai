# Reliability and operations

Jobs fail, processes stop and hosts disappear. This page covers the controls that decide what
happens next, and the commands that keep workers running.

## Retries, discards and snoozes

A job has three ways to defer or finish a run:

- `retry_later(reason, wait: seconds)`: retry, using up one of `max_attempts`. The default
  `max_attempts` is `1`, so set it higher on jobs that return `retry_later`, or they fail at once.
- `snooze(seconds)`: run again later without using an attempt, for “not yet” rather than “failed”.
- `discard(reason)`: stop and record the job as discarded, not failed.

A `Failure` or raised exception is matched against the rules declared on the class:

```ruby
retry_on Net::ReadTimeout, attempts: 5, wait: :exponential
retry_on "Faraday::TimeoutError", attempts: 3
retry_on :rate_limited, attempts: :unlimited, wait: ->(attempt, _error) { 60 * attempt }
discard_on :user_missing, report: true
```

Rules match exception classes, class names as strings, or failure symbols. `discard_on` rules are
checked first, then `retry_on` rules. Each `retry_on` rule counts its own attempts (5 by default, or
`:unlimited`). `max_attempts` applies to errors no rule matches and to `retry_later`, counting the
first run. Its default is `1`: **without a rule or a higher `max_attempts`, a job is never retried.**

Backoff can be `:polynomial`, `:exponential`, a number of seconds, or a lambda that receives the
attempt and the error. `jitter` adds randomness so retries don't arrive together.

## Unique jobs

`config.unique` keeps at most one pending job per key:

```ruby
config.unique = {}                                 # all arguments
config.unique = {by: :user_id}                     # these arguments
config.unique = {by: [:user_id], queue: true}      # also tell queues apart
config.unique = {by: [:report_id], period: 3600}   # count jobs that succeeded this hour
```

A duplicate returns `Failure[:duplicate, existing_job_id]` when enqueued. A job counts while it is
waiting, running or retrying. Without `period`, it stops counting when it succeeds, fails or is
discarded. With `period`, a successful job keeps counting until the period ends. Periods align to
multiples of `period` from the Unix epoch, by enqueue time.

All four backends enforce uniqueness. With `call_many`, the rest of the batch still stores, and each
skipped entry returns a `Unique::Duplicate` in its place.

## Concurrency limits

`config.concurrency` caps how many jobs sharing a key run at once. Only the SQL backend enforces it;
the others ignore it.

```ruby
config.concurrency = {limit: 1, key: :account_id}                 # one job per account at a time
config.concurrency = {limit: 2, key: ->(args) { "#{args[:account_id]}-#{args[:kind]}" }}
config.concurrency = {limit: 1, on_conflict: :discard}            # one at a time; drop the rest
```

| Option | Default | Meaning |
|---|---|---|
| `limit` | required | How many jobs with the same key may run at once. |
| `key` | `nil` | `nil` (one key for the job), an argument name, or a lambda returning a string. |
| `duration` | `900` | Seconds a slot is held at most, in case its release is lost. |
| `on_conflict` | `:block` | `:block` waits for a slot; `:discard` drops the job as discarded. |

`duration` is a safety net, not a timeout: if a job runs longer, another job with the same key may
start. Pick a value well above the job's normal run time.

## Timeouts

`config.timeout` sets a backstop in seconds. When it expires, `Mankai::Jobs::JobTimeoutError` is
raised inside the job and handled like any other error, so you can match it with `retry_on`.

```ruby
config.timeout = 30
retry_on Mankai::Jobs::JobTimeoutError, attempts: 2
```

Ruby's `Timeout` interrupts the job wherever it is. Prefer timeouts in the libraries the job calls,
such as HTTP clients and database statement timeouts, and use `config.timeout` as a last resort.

## Transactions

With the SQL backend, `config.transactional = true` runs the job and marks it finished in one
transaction on the app's connection. The job's writes and its completion commit or roll back
together, so a crash can't leave the work done but the job unfinished.

```ruby
config.transactional = true
```

The transaction stays open for the whole run, so keep transactional jobs short. They can't use
resumable steps: rolling back would undo work the steps recorded as done.

## Delivery is at least once

The SQL backend delivers at least once. Make every job idempotent:

- Use a natural key or a database constraint.
- Check whether the side effect already happened before repeating it.
- Store progress in the job's own rows or in `steps`.

What happens to an in-flight job depends on how its process stopped:

| Stop | Result |
|---|---|
| TERM or INT after `shutdown_timeout`, or QUIT | The job goes back to ready and runs again. |
| Worker crash or `kill -9` | Recorded as failed with `ProcessExitError`. |
| Supervisor killed | Children finish running jobs, deregister and exit. |
| Host lost | Recorded as failed with `ProcessPrunedError` after heartbeats stop. |

These failures skip the job's `retry_on` rules and `max_attempts`, and publish
`mankai.jobs.sql.fail_claims` rather than `mankai.jobs.fail`. Recover them by job id:

```ruby
backend = Hanami.app["queue.backend"]
backend.failed_jobs(limit: 20).map { |job| [job[:uuid], job[:job], job[:error]["class"]] }
backend.retry_failed("8f1c2d3e-...")
```

A stuck job on a live process is never recovered automatically, because heartbeats are per process;
add timeouts inside such jobs.

The SQL backend detail is in [Jobs SQL](../sql/jobs.md).

## Enqueuing inside a transaction

With the SQL backend, enqueuing inside an open transaction on the same database joins it by default:
a rollback drops the job, and the job is invisible until commit. Choose explicitly:

```ruby
Mankai::Jobs::SQL.backend(
  in_transaction: :after_commit # or :join (default), :raise
)
```

`:after_commit` writes the job after commit; the job is lost if the process dies in between.
`:raise` forbids enqueuing inside a transaction, which finds code that relies on either behaviour.
The setting changes meaning silently if you move jobs to another database, so decide before you
split databases.

## Middleware

Perform middleware wraps every run. Use it for concerns shared by all jobs:

```ruby
class Timing
  def call(envelope, job)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
  ensure
    Metrics.timing(envelope.job, Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
  end
end

config.middleware = [Timing.new]
```

Enqueue middleware is an object with `call(envelope)`. It returns an envelope, which it may change, or
a `Failure` to cancel the job. Built-in middleware covers logging (`log_jobs`) and locale capture
(`capture_locale`).

## Events

When the container has a `notifications` bus, jobs publish:

| Event | Payload |
|---|---|
| `mankai.jobs.enqueue` | `envelope:` |
| `mankai.jobs.enqueue_many` | `envelopes:` |
| `mankai.jobs.perform` | `envelope:, job:` plus `exception:` if it raised |
| `mankai.jobs.retry`, `.snooze`, `.discard`, `.fail` | `envelope:, outcome:` |

Backends publish their own events, such as `mankai.jobs.sql.claim`. Use events for metrics and
alerting instead of parsing logs.

The events are registered when the `queue` provider starts, and subscribing to an event that isn't
registered raises. Subscribe in the provider's `after(:start)` callback:

```ruby
# config/providers/queue.rb
Hanami.app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure do |config|
    # ...
  end

  after(:start) do
    target["notifications"].subscribe(:"mankai.jobs.fail") do |event|
      envelope = event[:envelope]
      target["logger"].error("Job #{envelope.job} (#{envelope.id}) failed: #{event[:outcome].error&.message}")
    end
  end
end
```

The callback runs wherever the provider starts: the web process, the console once you use a `queue.`
component, and `hanami jobs start`, with or without `--prepare`. To subscribe from another provider,
call `target.start(:queue)` in its `start` step before subscribing.

Set `config.error_reporter` to a callable that receives `(error, context_hash)` when a job fails for
good, or when a rule with `report: true` matches.

## Recurring tasks

Configure tasks on the provider:

```ruby
config.recurring = {
  "daily_digest" => {job: "jobs.send_digest", schedule: "0 7 * * *", args: {kind: "daily"}},
  "sweep" => {job: "jobs.sweep", schedule: "every 5 minutes", queue: "low"}
}
```

Or load a YAML file:

```ruby
config.recurring = Mankai::Jobs::Recurring.load_yaml(
  File.join(Hanami.app.root, "config/recurring.yml"),
  env: Hanami.env
)
```

```yaml
# config/recurring.yml
production:
  daily_digest:
    job: jobs.send_digest
    schedule: "0 7 * * *"
    args:
      kind: daily
    description: Morning digest email
  sweep:
    job: jobs.sweep
    schedule: every 5 minutes
    queue: low
    priority: 10
```

Each task takes `job` and `schedule`, and optionally `args`, `queue`, `priority` and `description`.
`schedule` is a cron line or a phrase such as `every 5 minutes` or `every day at 7am`. **Schedules run
in UTC** unless they name a zone: `"0 7 * * * Europe/Berlin"`.

Only the SQL backend runs recurring tasks, in the scheduler that `hanami jobs start` runs. Invalid
definitions raise at boot. Runs missed while no scheduler was running are skipped, not backfilled.
The SQL backend can also add tasks at runtime with `backend.schedule_recurring`.

The scheduler stores each run directly, without the enqueuer. The job's contract still checks the
arguments, but `before_enqueue` and `after_enqueue` callbacks, enqueue middleware and the
`mankai.jobs.enqueue` event are skipped, and `capture_locale` records no locale, so the job runs in
the default locale.

## Run workers

With the SQL backend, nothing runs jobs until you start the workers:

```bash
bundle exec hanami jobs start
bundle exec hanami jobs start --mode=async                # threads in one process instead of forks
bundle exec hanami jobs start --only=worker,dispatcher    # a subset of the processes
bundle exec hanami jobs start --prepare                   # load lazily
bundle exec hanami jobs start --provider=jobs_queue       # a provider not named "queue"
```

In development, add it to `Procfile.dev` so `bin/dev` runs it beside the web server:

```text
web: bundle exec hanami server
worker: bundle exec hanami jobs start
```

In production, run the same command as its own process, from the same release and environment as the
web process.

`start` boots the app before forking, so forked workers share memory with the parent. `--prepare`
prepares the app and starts only the jobs provider, for a faster start; other providers start when a
job first uses them. On Hanami 3.1+ with code reloading on, workers reload changed code between
jobs, never during one. The full list of options is in the [CLI reference](../../jobs/index.md#cli).

The SQL backend runs a supervisor, workers, a dispatcher and, when recurring tasks exist, a
scheduler. See [Jobs SQL](../sql/jobs.md) for the process model, signals, retention and admin commands.

## Next

- [Testing jobs](testing.md): the memory backend and enqueue assertions.
- [Jobs SQL](../sql/jobs.md): the production backend in detail.
- [Jobs reference](../../jobs/index.md): every setting and command.
