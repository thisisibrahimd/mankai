# How jobs work

This page explains the jobs model: what a job is, what happens between enqueuing and running, and
which backend to choose. Read it before you design jobs for a real feature.

## A job is a component

A job is an ordinary container component. Put it in `app/jobs/`, and Hanami registers it under the
`jobs` namespace:

```ruby
# app/jobs/send_welcome.rb
module Bookshelf
  module Jobs
    class SendWelcome < Bookshelf::Job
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

The container key is `"jobs.send_welcome"`. Jobs are resolved by key, never by constant name, and
only keys under the jobs namespace that resolve to a job can run. That rules out running arbitrary
classes through the queue.

## The lifecycle

```text
action, operation or console
        │
        ▼
   queue.enqueuer ──► backend
                       │  stores the envelope
                       ▼
                 worker process (hanami jobs start)
                       │  claims a due job
                       ▼
                  job#call(args)
                       │
          ┌────────────┼────────────┐
          ▼            ▼            ▼
      succeeded     retry        failed
```

An **envelope** is the stored job: its id, key, arguments, queue, priority, attempts, metadata and
scheduled time. The enqueuer builds it, the backend stores it, and the runner executes it. Middleware
and callbacks see the envelope.

## The provider

The jobs provider registers five components:

| Component | Purpose |
|---|---|
| `queue.enqueuer` | Stores jobs and returns a `Result` |
| `queue.backend` | The storage and runtime adapter |
| `queue.runner` | Runs one envelope and returns an outcome |
| `queue.builder` | Builds envelopes from a key and arguments |
| `queue.registry` | Resolves job keys across the app and its slices |

Name the provider something other than `jobs`, so these components can't be mistaken for jobs.
`queue` is the convention.

The full setup is in [Install Mankai](../../get-started/installation.md). A minimal provider looks
like this:

```ruby
# config/providers/queue.rb
require "mankai/jobs"
require "mankai/jobs/sql"

Hanami.app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure do |config|
    config.backend = Hanami.env?(:test) ? :memory : Mankai::Jobs::SQL.backend
  end
end
```

With the SQL backend, jobs run only while a worker process runs. Start one next to the web server
with `bundle exec hanami jobs start`; with `bin/dev`, add a line to `Procfile.dev`:

```text
web: bundle exec hanami server
worker: bundle exec hanami jobs start
```

## Backends

A backend decides where jobs live and what runs them. The same job code works with every backend, but
not every backend supports every feature.

| Backend | Runs jobs | Keeps jobs across a restart | Use it for |
|---|---|---|---|
| `:memory` | When the test calls `drain` | No | Tests |
| `:inline` | Immediately, in the caller | No | Scripts and one-off tasks |
| `:async` | On threads in the current process | No | Trying jobs out without a database |
| `Mankai::Jobs::SQL.backend` | In worker processes from `hanami jobs start` | Yes | Production |

The SQL backend persists jobs and adds priorities, concurrency limits, transactional jobs,
finished-job records and recurring tasks. Memory and async also support scheduling, retries and
unique jobs; inline runs each job once, at once. Each backend ignores the settings it doesn't
support, and the job still enqueues and runs without them. The full comparison is in
[Backends](../../jobs/index.md#backends).

Use `:memory` in tests. In development, use the SQL backend with a worker, as in production, so you
see jobs behave the way they will when deployed. `:async` needs no database and no worker, but jobs
still waiting when the process exits are lost, and `hanami jobs start` doesn't apply to it.

## The execution model

Hanami memoizes components outside tests, so one job instance may run on several threads. Keep
`#call` free of instance state. Everything a run needs arrives as an argument.

If a job needs the envelope, declare it:

```ruby
include Deps["logger"]

def call(user_id:, envelope:)
  logger.info("attempt #{envelope.attempts} for #{envelope.id}")
  Success()
end
```

The runner treats a job as successful when `#call` returns `Success(...)` or any value that isn't a
`Result`. `Failure`, `discard`, `retry_later` and `snooze` change what happens next; see
[Define and enqueue jobs](defining-and-enqueuing.md) and
[Reliability and operations](reliability-and-operations.md).

## Delivery is at least once

With the SQL backend, a job can run more than once. A worker that stops on purpose puts its job back
on the queue, where it runs again. A job whose worker crashed, or whose host disappeared, is recorded
as failed, and you can retry it by hand. Either way, part of the job may already have run. Design
each job to be safe to run twice: use an idempotency key, a database constraint, or a check before
the side effect.

The memory, inline and async backends don't persist jobs, so the guarantee doesn't apply there.

## When to use a job

Use a job when the response doesn't need the result:

- Sending email or notifications.
- Importing or exporting a file.
- Calling a slow or unreliable external API.
- Rebuilding a report or cache entry.
- Work that should retry after a transient failure.

Don't use a job when the response needs the result: validating input, loading the record a page
renders, or enforcing a rule the user must see immediately.

## Next

- [Define and enqueue jobs](defining-and-enqueuing.md): job classes, arguments and the enqueue API.
- [Reliability and operations](reliability-and-operations.md): retries, uniqueness and workers.
- [Jobs reference](../../jobs/index.md): every setting and result.
