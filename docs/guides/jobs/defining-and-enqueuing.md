# Define and enqueue jobs

This page covers the job class, its arguments and results, and the enqueue API. Use it after
[How jobs work](overview.md).

## The base class

Create one base job per app, the same way Hanami apps have `app/action.rb`:

```ruby
# app/job.rb
# auto_register: false
require "mankai/jobs"

module Bookshelf
  class Job < Mankai::Jobs::Job
  end
end
```

Settings, rules and callbacks are inherited, so put shared behaviour on the base class.

## Define a job

A job declares its queue, reliability rules, argument contract and collaborators, then implements
`#call`:

```ruby
# app/jobs/send_welcome.rb
module Bookshelf
  module Jobs
    class SendWelcome < Bookshelf::Job
      config.queue = "mailers"
      config.priority = 0
      config.max_attempts = 3
      config.backoff = :exponential
      config.jitter = 0.15

      contract do
        required(:user_id).filled(:integer)
      end

      retry_on Net::ReadTimeout, attempts: 5, wait: :exponential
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

The main settings:

| Setting | Default | What it controls |
|---|---|---|
| `queue` | `"default"` | The named queue. Can be a lambda over the arguments. |
| `priority` | `0` | Lower runs first within a queue (SQL backend only). Can be a lambda. |
| `max_attempts` | `1` | Runs for errors no rule matches, including the first. `1` never retries. |
| `backoff` | `:polynomial` | `:polynomial`, `:exponential`, seconds, or a lambda. |
| `jitter` | `0.15` | Randomness added to the retry delay, as a fraction of it. |
| `unique` | `nil` | At most one pending job per key. See [Reliability](reliability-and-operations.md#unique-jobs). |
| `timeout` | `nil` | Seconds a run may take before `JobTimeoutError` is raised inside it. |
| `concurrency` | `nil` | At most `limit` jobs per key running at once (SQL backend only). See [Reliability](reliability-and-operations.md#concurrency-limits). |

`record_output`, `preserve_finished` and `transactional` are covered in the
[reference](../../jobs/index.md#job-settings).

## Arguments are plain JSON

By default, arguments must survive a JSON round trip unchanged: strings, integers, finite floats,
booleans, nil, arrays, and hashes with string or symbol keys. Pass ids, not records:

```ruby
enqueuer.call("jobs.send_welcome", {user_id: user.id})
```

Anything else fails with `:unserializable_args`. To opt in to more types, configure serializers:

```ruby
config.serializers = [Mankai::Jobs::Serializers::Time, Mankai::Jobs::Serializers::Date]
config.serializers = Mankai::Jobs::Serializers::ALL # Time, Date, BigDecimal, Symbol
```

A serializer is any object with `key`, `match?(value)`, `dump(value)` and `load(dumped)`.

Use a contract to check the shape when the job is enqueued and again before it runs:

```ruby
contract do
  required(:user_id).filled(:integer)
  optional(:locale).filled(:string)
end
```

A contract failure returns `:invalid_args` from the enqueuer and prevents the run.

The job stores what the contract returns, so **keys the contract doesn't declare are dropped without
an error**. If `#call` takes `locale:` but the contract leaves it out, the job runs without it.
Declare every argument.

## What `#call` can return

| Return value | Outcome |
|---|---|
| `Success(...)` or any non-`Result` | The job succeeded. |
| `discard(reason)` | Finished, not recorded as failed. |
| `retry_later(reason, wait: seconds)` | Retried after `wait`, counted against `max_attempts`. |
| `snooze(seconds)` | Run again later without using an attempt. |
| `Failure(reason)` | Matched against retry and discard rules. |
| Raised exception | Matched against retry and discard rules. |

Without a matching rule, a `Failure` or exception retries with backoff while `max_attempts` allow,
then is recorded as failed.

`retry_later` counts against `max_attempts` too. With the default of `1`, the job fails at once, so
set `max_attempts` on any job that returns it:

```ruby
config.max_attempts = 5

def call(report_id:)
  return retry_later(:not_ready, wait: 30) unless report_ready?(report_id)
  # ...
end
```

Use `snooze` instead when waiting isn't a failure and shouldn't use up attempts.

Rules match exception classes, class names as strings, or failure symbols:

```ruby
retry_on Net::ReadTimeout, attempts: 5, wait: :exponential
retry_on "Faraday::TimeoutError", attempts: 3
retry_on :rate_limited, attempts: :unlimited, wait: 60
discard_on :user_missing, report: true
```

Each `retry_on` rule counts its own attempts. See [Reliability](reliability-and-operations.md) for
the full model.

## Callbacks

Each callback takes a method name or a block and runs on the job instance:

```ruby
before { |envelope| ... }                 # return a Failure to stop the run
after  { |envelope, result| ... }         # after a successful #call
around { |envelope, run| run.call }       # must call run and return its result
after_discard { |envelope, error| ... }   # given up: discarded or out of attempts
before_enqueue { |envelope| ... }         # return a Failure to cancel, or a changed Envelope
after_enqueue  { |envelope| ... }
```

Use `around` for metrics or tracing. Use `before_enqueue` to add metadata or reject work that is no
longer valid. Callbacks are inherited from the base class.

## Operations as jobs

Include `Mankai::Jobs::Performable` to turn another object into a job, such as a dry-operation:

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

The object keeps its own API and becomes enqueueable by key, here `"jobs.import_feed"`. Like any
component in `app/jobs/`, it must be defined under your app's `Jobs` namespace to load.

## Mailers

`MailerJob` delivers a Hanami mailer later:

```ruby
# app/jobs/deliver_mail.rb
module Bookshelf
  module Jobs
    class DeliverMail < Mankai::Jobs::MailerJob
      def initialize(mailers: Bookshelf::App, **) = super
    end
  end
end

enqueuer.call(
  "jobs.deliver_mail",
  {mailer: "mailers.welcome", input: {name: "Ada", email: "ada@example.com"}}
)
```

Only keys under `mailers.` are reachable. `input` is passed to `#deliver` as keywords, so keep it
JSON: pass ids and plain values, and load records inside the mailer.

`MailerJob` runs on the `mailers` queue. Make sure a worker serves that queue, or set `config.queue` in
your subclass. A delivery whose result isn't successful is retried up to 5 times. A raised exception
follows `max_attempts`, which is `1`, so it fails at once; add a `retry_on` rule to retry it:

```ruby
# app/jobs/deliver_mail.rb
module Bookshelf
  module Jobs
    class DeliverMail < Mankai::Jobs::MailerJob
      retry_on "Net::SMTPServerBusy", "Net::ReadTimeout", attempts: 5, wait: :exponential

      def initialize(mailers: Bookshelf::App, **) = super
    end
  end
end
```

## Resumable jobs

Declare `steps:` to receive a `Steps` object. Completed steps are skipped on a retry, and an
unfinished step resumes from its last cursor:

```ruby
def call(import_id:, steps:)
  steps.step(:download) { download(import_id) }

  steps.step(:process) do |step|
    rows(import_id, after: step.cursor).each do |row|
      process(row)
      step.advance!(row.id)
    end
  end
end
```

Code between checkpoints may run again after an interruption, so keep each unit of work idempotent.
Transactional jobs can't use resumable steps.

## Enqueue a job

Inject the enqueuer and call it with the job key and arguments:

```ruby
include Deps["queue.enqueuer"]

enqueuer.call("jobs.send_welcome", {user_id: 1})
enqueuer.call("jobs.send_welcome", {user_id: 1}, wait: 60)
enqueuer.call("jobs.send_welcome", {user_id: 1}, at: Time.now + 3600)
enqueuer.call("jobs.send_welcome", {user_id: 1}, queue: "low", priority: 5)
```

Enqueuing returns `Success(envelope)` or a `Failure`:

| Failure | Meaning |
|---|---|
| `[:unknown_job, msg]` | The key doesn't resolve to a job. |
| `[:invalid_args, errors]` | The contract rejected the arguments. |
| `[:unserializable_args, msg]` | An argument isn't JSON-safe. |
| `[:invalid_options, msg]` | An enqueue option is invalid. |
| `[:cancelled, value]` | `before_enqueue` or middleware cancelled the job. |
| `[:duplicate, existing_job_id]` | A unique job like it is already pending. |
| `[:backend_error, exception]` | The backend rejected the write. |

Handle failures where the job matters. A dropped job is often a bug the user never sees.

## Enqueue many jobs

`call_many` stores a batch and returns one result per request:

```ruby
enqueuer.call_many([
  ["jobs.send_welcome", {user_id: 1}],
  ["jobs.send_welcome", {user_id: 2}],
])
```

If any request fails, `call_many` enqueues nothing. With unique jobs, the skipped entries return a
`Unique::Duplicate` in place of the envelope.

## Slices

Register the provider in a slice to give it its own enqueuer:

```ruby
# slices/admin/config/providers/queue.rb
Admin::Slice.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure { |config| config.backend = Hanami.app["queue.backend"] }
end
```

The slice's enqueuer stores keys like `"admin:jobs.import"`. Any runner can resolve them, and the app
can enqueue a slice job by its qualified key. A slice's enqueuer turns unqualified keys such as
`"jobs.import"` into its own slice's keys; a qualified key such as `"main:jobs.sync"` still reaches
another slice.

The slice shares the app's backend, so workers run its jobs with the **app** provider's runner. Set
`middleware`, `log_jobs`, `retry_policy`, `error_reporter` and `recurring` on the app's provider;
on the slice's provider they have no effect. The slice's `enqueue_middleware`, `queue_prefix` and
`capture_locale` apply when it enqueues. Give both providers the same `serializers`.

## Next

- [Reliability and operations](reliability-and-operations.md): retries, uniqueness, transactions and
  workers.
- [Testing jobs](testing.md): exercise jobs without a worker.
- [Jobs reference](../../jobs/index.md): every setting and result.
