<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/mankai-wordmark-light.svg">
    <img src="assets/logo/mankai-wordmark.svg" alt="Mankai" width="320">
  </picture>
</p>

# Mankai

[![Test](https://github.com/thisisibrahimd/mankai/actions/workflows/test.yml/badge.svg)](https://github.com/thisisibrahimd/mankai/actions/workflows/test.yml)
[![Lint](https://github.com/thisisibrahimd/mankai/actions/workflows/lint.yml/badge.svg)](https://github.com/thisisibrahimd/mankai/actions/workflows/lint.yml)
[![RubyGems](https://img.shields.io/gem/v/mankai-jobs.svg)](https://rubygems.org/gems/mankai-jobs)

Mankai is a set of gems that add background jobs, caching, and WebSockets to
[Hanami](https://hanamirb.org) 3 apps. It's for Hanami developers who want these features to work
the way the rest of their app does. You register a provider, inject the component with `Deps`, and
call it, as you would any other Hanami component. Each feature works on its own, and you choose
where its data lives: in memory, in files, or in your app's SQL database.

Mankai is a community project; the Hanami team doesn't maintain it. The name comes from 満開
(*mankai*), "full bloom."

## Learn Mankai

If you're new to Mankai, or to background jobs, caching, or WebSockets, follow this path:

1. Read [Core concepts](docs/explanation/concepts.md) to learn what each feature does and when to
   use it.
2. Follow [Install Mankai](docs/get-started/installation.md) to add the gems you need.
3. Follow one tutorial:
   - [Run your first background job](docs/get-started/tutorials/first-job.md)
   - [Cache your first view fragment](docs/get-started/tutorials/first-cache.md)
   - [Add your first WebSocket channel](docs/get-started/tutorials/first-websocket.md)
4. Read the [guides](docs/guides/index.md) for the tasks you meet in a real app.

To read these pages as a website on your machine, run `make docs/deps` and then `make docs/serve`.

## Quick start

This quick start adds background jobs that run in a separate worker process and are stored in your
app's database. It assumes a Hanami 3 app with a configured database. The samples use `Bookshelf`
as the app's module name; replace it with your own.

1. Add the jobs gems to your `Gemfile`. The `:cli` group makes the `hanami jobs` commands
   available:

    ```ruby
    # Gemfile
    gem "mankai-jobs", group: [:default, :cli]
    gem "mankai-jobs-sql", group: [:default, :cli]
    ```

2. Install the bundle:

    ```bash
    bundle install
    ```

3. Create a base class for your jobs in `app/job.rb`:

    ```ruby
    # app/job.rb
    # auto_register: false
    require "mankai/jobs"

    module Bookshelf
      class Job < Mankai::Jobs::Job
      end
    end
    ```

4. Register the queue provider in `config/providers/queue.rb`:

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

5. Create a job in `app/jobs/send_welcome.rb`. Hanami registers it under the key
   `"jobs.send_welcome"`:

    ```ruby
    # app/jobs/send_welcome.rb
    module Bookshelf
      module Jobs
        class SendWelcome < Bookshelf::Job
          include Deps["logger"]

          def call(user_id:)
            logger.info("Welcome, user #{user_id}")
            Success()
          end
        end
      end
    end
    ```

6. Install the jobs tables:

    ```bash
    bundle exec hanami jobs install
    ```

7. Run the migrations:

    ```bash
    bundle exec hanami db migrate
    ```

8. In another terminal, start a worker:

    ```bash
    bundle exec hanami jobs start
    ```

    To start the worker with `bin/dev` instead, add `worker: bundle exec hanami jobs start` to
    `Procfile.dev`.

9. Enqueue the job from any component:

    ```ruby
    include Deps["queue.enqueuer"]

    enqueuer.call("jobs.send_welcome", {user_id: user.id})
    ```

    The worker runs the job and logs the welcome message.

To add the cache or WebSockets, and to prepare MySQL, MariaDB, or SQLite, see
[Install Mankai](docs/get-started/installation.md).

## What's in this repository

The repository contains seven gems and a demo app:

| Path | Contents |
|---|---|
| [`gems/mankai-id`](gems/mankai-id) | Lowercase ULIDs and prefixed ids: generation, parsing, and binary conversion, with no Hanami dependency. |
| [`gems/mankai-jobs`](gems/mankai-jobs) | Background jobs: define, enqueue, retry, and schedule jobs, with memory, inline, and async backends, test helpers, and the `hanami jobs` commands. |
| [`gems/mankai-jobs-sql`](gems/mankai-jobs-sql) | A SQL backend that stores jobs in your database and runs them in separate worker processes. |
| [`gems/mankai-cache`](gems/mankai-cache) | A cache component and the `cache` view helper, with memory, file, and null stores. |
| [`gems/mankai-cache-sql`](gems/mankai-cache-sql) | A SQL store that shares cache entries between processes and servers. |
| [`gems/mankai-sockets`](gems/mankai-sockets) | A WebSocket endpoint, channels, a browser client, and an in-memory backend. |
| [`gems/mankai-sockets-sql`](gems/mankai-sockets-sql) | A SQL backend that carries broadcasts between processes. |
| [`examples/demo_app`](examples/demo_app) | A Hanami 3 app on PostgreSQL that uses jobs, the cache, and WebSockets together. |

Each gem's README is its reference. To write your own jobs backend, see the
[`mankai-jobs` README](gems/mankai-jobs/README.md).

## Contribute

To install dependencies, run the linters, and run every test suite, run:

```bash
make deps
make lint/all
make test/all
```

To list every `make` target, run `make`. For the per-gem test targets, other databases, the demo
app, the docs site, and the release process, see [Development](docs/contributing/development.md).
Before you change code, read the [design principles](PRINCIPLES.md) and the
[contribution guidelines](CONTRIBUTING.md). To report a vulnerability, see the
[security policy](SECURITY.md).
