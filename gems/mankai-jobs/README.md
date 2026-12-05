<img src="../../assets/logo/mankai-logo.svg" alt="Mankai" width="72">

# mankai-jobs

Background jobs for Hanami apps, with nothing hidden:

- **A job is an ordinary component.** `app/jobs/send_welcome.rb` registers as `"jobs.send_welcome"` and gets its collaborators through `Deps`.
- **Enqueuing is explicit.** You inject an `Enqueuer`, and it returns a `Result` instead of raising.
- **Arguments are plain JSON.** An optional dry-schema contract checks them when the job is enqueued and again before it runs. Other types need opt-in serializers.
- **Jobs are found by container key, never by constant name.** Only keys under the jobs namespace that resolve to a job can run.
- **Behaviour is declared on the job class.** Retries, discards and callbacks are all visible in one place, and a replaceable `RetryPolicy` interprets them.
- **Storage is a backend you choose per environment.** Other gems can add backends.

| Backend | Gem | Use |
|---|---|---|
| `:memory` | built in | tests: jobs wait until you `drain` them |
| `:inline` | built in | scripts: jobs run as they are enqueued |
| `:async` | built in | development: a thread pool in the current process, no setup, nothing persisted |
| `Mankai::Jobs::SQL.backend(...)` | [`mankai-jobs-sql`](https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-jobs-sql) | production: PostgreSQL, MySQL 8+, MariaDB 10.6+, SQLite |

## Setup

```ruby
# Gemfile: the :cli group adds the `hanami jobs ...` commands
gem "mankai-jobs", group: [:default, :cli]
gem "mankai-jobs-sql", group: [:default, :cli]
```

```ruby
# app/job.rb
# auto_register: false
require "mankai/jobs"

module Bookshelf
  class Job < Mankai::Jobs::Job
  end
end
```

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
        Mankai::Jobs::SQL.backend(workers: [{queues: ["default", "mailers"], threads: 3}])
      end
  end
end
```

With the SQL backend, jobs run in a separate worker process. Install its tables (see [mankai-jobs-sql](https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-jobs-sql#install)), then run `bundle exec hanami jobs start` next to your web server. With `bin/dev`, add it to `Procfile.dev`:

```text
web: bundle exec hanami server
worker: bundle exec hanami jobs start
```

The provider registers these components:

- `queue.enqueuer`
- `queue.backend`
- `queue.runner`
- `queue.builder`
- `queue.registry`

Give the provider a different name from the jobs namespace (`"jobs"`), so its own components can never be mistaken for jobs.

### Backends

`config.backend` takes `:memory`, `:inline`, `:async`, a backend from an adapter gem such as mankai-jobs-sql, or your own. They don't all support every job setting. A setting a backend doesn't support is ignored: the job is enqueued and runs without it.

|  | Memory | Inline | Async | SQL |
|---|---|---|---|---|
| Runs jobs | when you call `drain` (tests) | at once, in the caller | on threads in this process | in worker processes (`hanami jobs start`) |
| Scheduling (`at:`, `wait:`) | yes | ignored | yes | yes |
| Retries and snooze | yes | no: a job runs once | yes | yes |
| `priority` | ignored: first in, first out | ignored | ignored | yes |
| Unique jobs | yes | yes | yes | yes |
| `timeout` | yes | yes | yes | yes |
| Concurrency limits | ignored | ignored | ignored | yes |
| `transactional` | ignored | ignored | ignored | yes |
| Keeps finished jobs (`record_output`, `preserve_finished`, `hanami jobs clear`) | no | no | no | yes |
| Recurring tasks | no | no | no | yes |
| Jobs survive a restart | no | – | no | yes |

`backend_options` configures the built-in backends:

- `:inline` takes `raise_on_failure:` (default `true`). A job that doesn't succeed makes the enqueue return `Failure[:backend_error, Mankai::Jobs::JobFailedError]`, so scripts notice. With `false`, the failure is only logged and the enqueue succeeds.
- `:async` takes `threads:` (default `3`) and `shutdown_timeout:` (default `5` seconds, how long running jobs get to finish when the app stops). Jobs still waiting when the process exits are lost.
- `:memory` takes none.

`hanami jobs start` needs a backend with worker processes, such as the SQL backend. With `:memory`, `:inline` or `:async` it stops with an error, because jobs run inside the process that enqueued them.

### Provider settings

| Setting | Default | |
|---|---|---|
| `backend` | `:memory` | `:memory`, `:inline` or `:async`; a factory (`call(context)`, such as `SQL.backend(...)`); or a backend object |
| `backend_options` | `{}` | options for a built-in backend (see [Backends](#backends)) |
| `jobs_namespace` | `"jobs"` | container namespace jobs are resolved from |
| `middleware` | `[]` | perform middleware, outermost first (see [Middleware](#middleware)) |
| `enqueue_middleware` | `[]` | enqueue middleware |
| `log_jobs` | `true` | log the start and end of each job |
| `retry_policy` | `nil`, which uses `RetryPolicy.new` | any object with the same `#call` |
| `error_reporter` | `nil` | `call(error, context)`, called when a job fails for good, or when a rule with `report: true` matches. `context` is `{job:, id:, attempts:, status:}` |
| `serializers` | `[]` | opt-in argument types (see [Arguments](#arguments)) |
| `queue_prefix` | `nil` | `"staging"` turns `"default"` into `"staging_default"` |
| `capture_locale` | `false` | run each job in the locale it was enqueued in (needs an `"i18n"` component) |
| `recurring` | `{}` | recurring task definitions (see [Recurring tasks](#recurring-tasks)) |
| `registry` | `nil`, which spans the app and its slices | job lookup |
| `logger_key` | `"logger"` | container key of the logger; without one, logs go to `$stdout` |
| `notifications_key` | `"notifications"` | container key of the [events](#events) bus; without one, no events are published |
| `i18n_key` | `"i18n"` | container key used by `capture_locale` |
| `clock` | `-> { Time.now.utc }` | returns the current time; override it in tests |

## Jobs

```ruby
# app/jobs/send_welcome.rb
module Bookshelf
  module Jobs
    class SendWelcome < Bookshelf::Job
      config.queue = "mailers"
      config.max_attempts = 3

      contract do
        required(:user_id).filled(:integer)
      end

      retry_on Net::ReadTimeout, "Faraday::TimeoutError", attempts: 5, wait: :exponential
      retry_on :rate_limited, attempts: :unlimited, wait: ->(attempt, _error) { 60 * attempt }
      discard_on :user_missing, report: true

      include Deps["repos.user_repo", "mailers.welcome"]

      def call(user_id:)
        user = user_repo.find(user_id) or return Failure(:user_missing)
        welcome.deliver(user:)
        Success()
      end
    end
  end
end
```

### Job settings

Set these with `config.<name> = ...` on the job class. They're inherited, so put shared ones on `Bookshelf::Job`.

| Setting | Default | |
|---|---|---|
| `queue` | `"default"` | the queue name, or `->(args) { ... }` |
| `priority` | `0` | lower runs first within a queue, or `->(args) { ... }`; only the SQL backend uses it |
| `max_attempts` | `1` | runs for errors no rule matches, including the first. `1` never retries |
| `backoff` | `:polynomial` | delay between those retries: `:polynomial` (`attempt**4 + 2` seconds), `:exponential` (`3 * 2**(attempt - 1)`), seconds, or `->(attempt, error) { seconds }` |
| `jitter` | `0.15` | random extra delay, as a fraction of the backoff |
| `concurrency` | `nil` | at most `limit` jobs per key running at once (see [Concurrency limits](#concurrency-limits)) |
| `unique` | `nil` | at most one pending job per key (see [Unique jobs](#unique-jobs)) |
| `timeout` | `nil` | seconds a run may take; then `Mankai::Jobs::JobTimeoutError` is raised inside it, and handled like any error (match it with `retry_on`) |
| `record_output` | `false` | keep the value of a successful run (`Success(value)` or a plain return value). It must be JSON-safe; otherwise it's logged and skipped, and the job still succeeds |
| `preserve_finished` | `nil` | `false` deletes this job once it finishes, `true` keeps it; `nil` uses the backend's setting. Failed jobs are always kept |
| `transactional` | `false` | run the job and mark it finished in one database transaction (SQL backend), so its writes and its completion commit or roll back together |

### Results and rules

`#call` may return:

- `Success(...)` or any non-Result value: the job succeeded.
- `discard(reason)`: the job is finished, and not recorded as failed.
- `retry_later(reason, wait: seconds)`: the job is retried after `wait` seconds (or the backoff), counted against `max_attempts`. With the default `max_attempts` of 1, it fails at once, so raise `max_attempts` on jobs that use it.
- `snooze(seconds)`: the job runs again later without using up an attempt, for "not yet" rather than "failed" (a rate limit, a file still uploading). Each snooze is counted in `envelope.metadata["snoozes"]`.
- any other `Failure`, or a raised error: the job is retried or discarded by the first matching rule. With no matching rule, it's retried with backoff while `max_attempts` allow, then recorded as failed.

Rules match exception classes, class names (for classes that may not be loaded), or failure symbols (`Failure(:rate_limited)` or `Failure[:rate_limited, details]`):

- `retry_on *errors, attempts: 5, wait: :polynomial, jitter: nil, report: false` retries a matching error until the rule's own `attempts` (or `:unlimited`) are used up, then fails. Each rule counts its own attempts, apart from `max_attempts`.
- `discard_on *errors, report: false` finishes the job without recording a failure.
- `report: true` also calls the provider's `error_reporter`.

`discard_on` rules are checked first, then `retry_on` rules, then `retry_later` and `max_attempts`.

A job runs until it finishes. A raised `SignalException` or `NoMemoryError` is not rescued; every other exception, including `ScriptError` and `SystemExit`, is treated like any other error.

**Hanami memoizes components outside tests, so a job instance may be shared between threads.** Keep `#call` free of instance state. Everything a run needs arrives as arguments. To read the envelope, declare `envelope:`:

```ruby
def call(user_id:, envelope:)
  envelope.id; envelope.attempts; envelope.metadata
end
```

### Unique jobs

Enqueuing a job equal to one that's still pending returns `Failure[:duplicate, existing_job_id]`:

```ruby
config.unique = {}                                 # equal when all arguments are equal
config.unique = {by: :user_id}                     # ... or these arguments: :name, [:a, :b], or ->(args) { ... }
config.unique = {by: [:user_id], queue: true}      # also tell queues apart
config.unique = {by: [:report_id], period: 3600}   # also counts jobs that succeeded within the same hour
```

- **When it stops counting:** a job counts while it's waiting, running or retrying. Without `period`, it stops counting once it succeeds, fails or is discarded. With `period`, a job that succeeded keeps counting until its period ends; periods are aligned to multiples of `period` from the Unix epoch, by enqueue time.
- **Batches:** `call_many` stores the rest of a batch, and returns a `Unique::Duplicate` in place of each skipped job.
- **Backends:** the memory, inline, async and SQL backends enforce uniqueness.

### Concurrency limits

```ruby
config.concurrency = {limit: 1, key: :account_id}
config.concurrency = {limit: 3, key: ->(args) { "#{args[:account_id]}-#{args[:kind]}" }, duration: 300}
config.concurrency = {limit: 1, on_conflict: :discard}
```

| Option | Default | |
|---|---|---|
| `limit` | required | how many jobs with the same key may run at once |
| `key` | `nil` | `nil` (one key for the whole job), the name of an argument, or `->(args) { string }`. The job key is always part of it |
| `duration` | `900` | seconds a slot is held at most, in case its release is lost. Pick a value well above the job's normal run time |
| `on_conflict` | `:block` | `:block` waits for a free slot; `:discard` drops the job, recorded as discarded |

Only the SQL backend enforces limits; the others ignore them.

### Timeouts and transactions

**Timeouts** use Ruby's `Timeout`, which interrupts the job wherever it is. Prefer timeouts in the libraries a job calls (HTTP clients, database statement timeouts), and use `timeout` as a backstop.

**Transactional jobs** can't use resumable `steps:`: rolling back a run would undo work that the steps recorded as done.

### Callbacks

Each callback takes a method name or a block, and runs on the job instance:

```ruby
before { |envelope| ... }                 # return a Failure to stop the run with it
after  { |envelope, result| ... }         # after a successful #call
around { |envelope, run| run.call }       # must call run and return its result
after_discard { |envelope, error| ... }   # given up: discarded, or failed with no attempts left
before_enqueue { |envelope| ... }         # return a Failure to cancel, or a changed Envelope
after_enqueue  { |envelope| ... }
```

Settings, rules and callbacks are inherited, so define shared ones on `Bookshelf::Job`.

### Operations as jobs

`Mankai::Jobs::Job` is `Mankai::Jobs::Performable` plus a base class. Include `Performable` to turn another object into a job, such as a dry-operation:

```ruby
# app/jobs/import_feed.rb
module Bookshelf
  module Jobs
    class ImportFeed < Bookshelf::Operation
      include Mankai::Jobs::Performable
      config.queue = "imports"

      def call(feed_id:)
        feed = step fetch(feed_id)
        step store(feed)
      end
    end
  end
end
```

It lives in `app/jobs/`, so its key is `"jobs.import_feed"`. A dry-operation returns `Success` or `Failure`, which the job treats like any other result.

### Resumable jobs

To receive a `Steps` object, declare `steps:`. Completed steps are skipped when the job runs again, and an unfinished step resumes from its last cursor:

```ruby
def call(import_id:, steps:)
  steps.step(:download) { download(import_id) }

  steps.step(:process) do |step|
    rows(import_id, after: step.cursor).each do |row|
      process(row)
      step.advance!(row.id) # saves the cursor; pauses here if the worker is stopping
    end
  end

  steps.step(:finish) { notify(import_id) }
end
```

- **When the worker stops:** a job that reaches a checkpoint while its worker is stopping is re-enqueued, without using up an attempt.
- **On a retry after an error:** progress is kept.
- **Between checkpoints:** code may run again after an interruption or a crash, so keep each unit of work idempotent.

### Mailers

`MailerJob` delivers a Hanami mailer later. Subclass it in your app:

```ruby
# app/jobs/deliver_mail.rb
module Bookshelf
  module Jobs
    class DeliverMail < Mankai::Jobs::MailerJob
      def initialize(mailers: Bookshelf::App, **) = super
    end
  end
end
```

```ruby
enqueuer.call("jobs.deliver_mail", {mailer: "mailers.welcome", input: {name: "Ada", email: "ada@example.com"}})
```

- **Queue:** it runs on the `mailers` queue, so make sure a worker serves it, or set `config.queue` in your subclass.
- **Mailers:** only keys under `mailers.` can be reached. An unknown key fails the job.
- **Input:** `input` is passed to `#deliver` as keywords. Keep it JSON: pass ids or plain values, and load records inside the mailer.
- **Retries:** a delivery whose result isn't successful is retried up to 5 times, with exponential backoff. A raised exception follows `max_attempts`, which is 1, so it fails at once. Add `retry_on` rules to your subclass to retry it.

## Enqueuing

```ruby
include Deps["queue.enqueuer"]

enqueuer.call("jobs.send_welcome", {user_id: 1})
enqueuer.call("jobs.send_welcome", {user_id: 1}, wait: 60, queue: "low", priority: 5)
enqueuer.call("jobs.send_welcome", {user_id: 1}, at: Time.now + 3600)
enqueuer.call_many([["jobs.send_welcome", {user_id: 1}], ["jobs.send_welcome", {user_id: 2}]])
```

| Option | |
|---|---|
| `wait:` | run no earlier than this many seconds from now |
| `at:` | run no earlier than this `Time` (not with `wait:`) |
| `queue:` | overrides the job's `queue` setting (the `queue_prefix` is still added) |
| `priority:` | overrides the job's `priority` setting |

The result is `Success(envelope)` or a `Failure`:

- `[:unknown_job, msg]`
- `[:invalid_args, errors]`
- `[:unserializable_args, msg]`
- `[:invalid_options, msg]`
- `[:cancelled, value]`: a `before_enqueue` callback or enqueue middleware cancelled the job.
- `[:duplicate, existing_job_id]`: a unique job like it is already pending.
- `[:backend_error, exception]`: the backend raised, or an inline job failed (see [Backends](#backends)).

`call_many` enqueues nothing if any request fails. It returns `Success` with one entry per request.

## Arguments

By default, only values that survive a JSON round trip unchanged are accepted: strings, integers, finite floats, booleans, nil, arrays, and hashes with string or symbol keys. Anything else fails with `:unserializable_args`, so you pass ids, not records. `envelope` and `steps` are reserved names.

**Contracts** are dry-schema JSON schemas. They run when the job is enqueued and again before it runs:

```ruby
contract do
  required(:user_id).filled(:integer)
  optional(:locale).filled(:string)
end
```

A job with a contract stores only what the contract returns: **keys the contract doesn't declare are dropped without an error**, and values are coerced as dry-schema's JSON schemas do. Declare every argument `#call` takes.

You can opt in to more types:

```ruby
config.serializers = [Mankai::Jobs::Serializers::Time, Mankai::Jobs::Serializers::Date]
config.serializers = Mankai::Jobs::Serializers::ALL # Time, Date, BigDecimal, Symbol
```

A serializer is any object with `key`, `match?(value)`, `dump(value)` and `load(dumped)`.

## Slices

Register the same provider in a slice:

```ruby
# slices/admin/config/providers/queue.rb
Admin::Slice.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure { |config| config.backend = Hanami.app["queue.backend"] }
end
```

The slice's enqueuer stores keys like `"admin:jobs.import"`:

- Any runner can resolve them, so one set of workers serves the app and its slices.
- The app can enqueue a slice's job by its qualified key.
- A slice's enqueuer turns unqualified keys (`"jobs.import"`) into its own slice's keys. Qualified keys (`"main:jobs.sync"`) still reach other slices, so the prefix is a convenience, not a boundary.

**A slice that shares the app's backend shares the app's runner.** Workers run every job with the app provider's settings, so set these on the app's provider: `middleware`, `log_jobs`, `retry_policy`, `error_reporter`, `recurring`, and the restoring half of `capture_locale`. The slice's own settings apply only when it enqueues: `enqueue_middleware`, `queue_prefix`, `capture_locale` and `serializers`. Use the same `serializers` in both, so workers can load what the slice stored.

## Middleware

Perform middleware wraps every run. Use it for concerns shared by all jobs:

```ruby
class Timing
  def call(envelope, job)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield # must be returned
  ensure
    Metrics.timing(envelope.job, Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
  end
end

config.middleware = [Timing.new]
```

Enqueue middleware is an object with `call(envelope)`, returning an Envelope (which may be changed, for example to add `metadata`) or a `Failure` to cancel.

Built-in middleware:

- `Middleware::Logging` (from `log_jobs`) logs structured, tagged entries with Hanami's logger, and plain lines with a standard `Logger`.
- `Middleware::Locale` (from `capture_locale`) stores the locale at enqueue, and runs the job in `i18n.with_locale`.

## Events

When the container has a `"notifications"` bus (dry-monitor, as in Hanami apps), these events are published:

| Event | Payload |
|---|---|
| `mankai.jobs.enqueue` | `envelope:` |
| `mankai.jobs.enqueue_many` | `envelopes:` |
| `mankai.jobs.perform` | `envelope:, job:` (plus `exception:` if it raised) |
| `mankai.jobs.retry`, `.snooze`, `.discard`, `.fail` | `envelope:, outcome:` |

Backends publish their own events (such as `mankai.jobs.sql.claim`).

The events are registered when the `queue` provider starts, and dry-monitor raises if you subscribe to an event that isn't registered yet. So subscribe from the provider itself, once it has started:

```ruby
# config/providers/queue.rb
Hanami.app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure do |config|
    # ...
  end

  after(:start) do
    target["notifications"].subscribe(:"mankai.jobs.fail") do |event|
      target["logger"].error("Job #{event[:envelope].job} failed: #{event[:outcome].error&.message}")
    end
  end
end
```

This runs wherever the provider starts: in the web process, in the console when you first use a `queue.` component, and in `hanami jobs start`, including with `--prepare`. To subscribe from another provider, call `target.start(:queue)` in its `start` step first.

## Recurring tasks

```ruby
config.recurring = {
  "daily_digest" => {job: "jobs.send_digest", schedule: "0 7 * * *", args: {kind: "daily"}},
  "sweep" => {job: "jobs.sweep", schedule: "every 5 minutes", queue: "low", priority: 10,
              description: "Delete expired drafts"}
}
# or read a file explicitly (a missing file means no tasks):
config.recurring = Mankai::Jobs::Recurring.load_yaml(File.join(Hanami.app.root, "config/recurring.yml"), env: Hanami.env)
```

```yaml
# config/recurring.yml
production:
  daily_digest:
    job: jobs.send_digest
    schedule: "0 7 * * *"
    args:
      kind: daily
```

| Key | |
|---|---|
| `job` | required: the job key |
| `schedule` | required: a cron line (`"0 7 * * *"`) or a phrase (`"every 5 minutes"`, `"every day at 7am"`). Times are UTC unless the schedule names a zone (`"0 7 * * * Europe/Berlin"`) |
| `args` | the job's arguments, `{}` by default |
| `queue` | overrides the job's queue |
| `priority` | overrides the job's priority |
| `description` | a note for people reading the configuration |

- Invalid definitions raise at boot.
- Runs missed while no scheduler was running are skipped, not backfilled.
- The SQL backend can also add tasks at runtime.
- **Recurring runs don't go through the enqueuer.** The scheduler stores them directly, so `before_enqueue` and `after_enqueue` callbacks, enqueue middleware and the `mankai.jobs.enqueue` event don't apply, and `capture_locale` stores no locale: the job runs in the default locale. The contract still checks the arguments.

## Testing

```ruby
require "mankai/jobs/testing"

RSpec.configure do |config|
  config.include Mankai::Jobs::Testing
  config.before { jobs_backend.clear }
end
```

`jobs_backend` is `Hanami.app["queue.backend"]`, which must be the memory backend. Override the method if your provider has another name, or to use a slice's backend.

```ruby
expect { post "/signup", email: "ada@example.com" }
  .to enqueue_job("jobs.send_welcome").with(user_id: 1).on_queue("mailers").once
expect(jobs_backend).to have_enqueued_job("jobs.send_welcome").at(Time.now..Time.now + 60)
```

`enqueue_job` looks at what the block enqueued; `have_enqueued_job` looks at everything enqueued so far. Both chain:

| Matcher | Matches |
|---|---|
| `.with(user_id: 1)` | exactly these arguments, as stored: every argument must be given |
| `.on_queue("mailers")` | the queue, as stored: with a `queue_prefix`, give the prefixed name |
| `.with_priority(5)` | the priority |
| `.at(time)` | the scheduled time (within a millisecond), or a `Range` of times |
| `.once`, `.twice`, `.exactly(n)` | how many matching jobs; without one, at least one |

```ruby
perform_enqueued_jobs { post "/signup", ... } # runs what the block enqueued (and what that enqueues)
perform_enqueued_jobs                         # runs every due job
perform_enqueued_jobs(now: Time.now + 3600)   # ... treating jobs due by then as due
jobs_backend.drain                            # runs every due job; returns the outcomes
jobs_backend.enqueued                         # waiting jobs (envelopes)
jobs_backend.failed                           # outcomes of jobs that failed
```

A retry goes back into the backend with its retry time, so a drain runs it only once it's due. Drain with a later `now:` to run it.

With Minitest:

```ruby
include Mankai::Jobs::Testing::Assertions # includes Mankai::Jobs::Testing

assert_enqueued_job("jobs.send_welcome", {user_id: 1}, queue: "mailers") { post "/signup", ... }
assert_enqueued_job("jobs.send_welcome", priority: 5, at: Time.now..Time.now + 60, count: 1)
assert_enqueued_jobs(2) { ... }
assert_enqueued_jobs(1, "jobs.send_welcome") { ... }
assert_no_enqueued_jobs("jobs.send_welcome") { ... }
```

A job is a component, so unit-test it by calling it: `Hanami.app["jobs.send_welcome"].call(user_id: 1)`.

## CLI

The commands are added when the gem is in the Gemfile's `:cli` group.

```bash
hanami jobs start [--mode=fork|async] [--only=worker,dispatcher,scheduler] [--prepare] [--provider=queue]
hanami jobs install [--backend=sql] [--table-prefix=jobs_]
hanami jobs clear [--older-than=86400] [--queue=NAME] [--provider=queue]
```

| Command | Option | Default | |
|---|---|---|---|
| `start` | `--mode` | `fork` | run each process as a fork (`fork`) or as threads in one process (`async`) |
| | `--only` | all | comma-separated process kinds to run: `worker`, `dispatcher`, `scheduler` |
| | `--prepare` | off | prepare the app (lazy loading) and start only the jobs provider, instead of booting it. Starts faster, but forks share less memory, and other providers start only when a job uses them |
| | `--provider` | `queue` | name of the provider that registers mankai-jobs |
| `install` | `--backend` | `sql` | the backend whose files to install (database migrations, for SQL) |
| | `--table-prefix` | `jobs_` | prefix for the SQL tables |
| `clear` | `--older-than` | `86400` | delete finished jobs older than this many seconds |
| | `--queue` | all queues | only this queue |
| | `--provider` | `queue` | name of the provider that registers mankai-jobs |

`start` runs until it receives TERM or INT (graceful) or QUIT (immediate). It needs a backend with worker processes, such as the SQL backend.

On Hanami 3.1+ with `code_reloading` on (the development default), workers reload changed code between jobs, never during one.

## Writing a backend (such as mankai-jobs-redis)

1. Include `Mankai::Jobs::Backend`, and implement:
   - Required: `push(envelope)`. `Backend` provides a `push_many(envelopes)` that calls `push` for each; override it to store a batch at once.
   - Optional, only if your backend supports them: `run(**options)`, `push_recurring(envelope, task_key:, run_at:)`, `clear_finished(older_than:)` and `close`.
   - To enforce unique jobs, return a `Unique::Duplicate` from `push` in place of a job you didn't store, and free the key when a job ends, as `envelope.unique.released_by?(status)` says. `Unique::Locks` does this in memory.
   - If you keep finished jobs, store `outcome.output`, and follow `envelope.preserve_finished` when it isn't `nil`.
2. Run each job with `context.runner.call(envelope, interrupted: -> { stopping? })`. It never touches storage, and returns an `Outcome` whose `status` is one of:
   - `:succeeded`
   - `:discarded`
   - `:retry`: at `retry_at`. Store `metadata`, and use up an attempt only if `counts_attempt?` (false when `retry_reason` is `:interrupted` or `:snoozed`). `Backend.retried(envelope, outcome)` builds the next envelope.
   - `:failed`: with `error`.
3. Expose a factory: any object responding to `call(context)` (a `Mankai::Jobs::Context`) that returns your backend.
4. To publish your own events, call `context.instrumenter.register(:"redis.claim")` when the backend is built, so apps can subscribe before the first one fires, and `context.instrumenter.instrument(:"redis.claim", **payload)` to publish `mankai.jobs.redis.claim`.

```ruby
module Mankai::Jobs::Redis
  def self.backend(**options) = ->(context) { Backend.new(context, **options) }
end

config.backend = Mankai::Jobs::Redis.backend(url: ENV["REDIS_URL"])
```

`Mankai::Jobs::Runtime` provides storage-neutral building blocks for worker processes:

- `ThreadPool`
- `Timer`
- `Sleeper`: an interruptible sleep that is safe to wake from signal handlers.
