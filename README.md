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

Jobs, caching and more for [Hanami](https://hanamirb.org). Community gems, not made by the Hanami team, that bring the stack to full bloom (満開, *mankai*).

They plug into any Hanami app through its own extension points: providers (`register_provider(:cache, from: :mankai_cache)`), `Deps[...]`, slices, view helpers and `hanami` CLI commands. They are built the Hanami way: jobs and the cache are container components, enqueuing returns a `Result`, and storage is a backend or store you choose.

**New to Mankai, or new to background jobs, caching or websockets?** Start with
[Core concepts](docs/concepts.md), then follow the [installation guide](docs/get-started/installation.md)
and one tutorial: [jobs](docs/tutorials/first-job.md), [cache](docs/tutorials/first-cache.md) or
[websockets](docs/tutorials/first-websocket.md). Then read the [guides](docs/guides/index.md)
for the decisions and failure modes. The same content is in the local docs site
(`make docs/deps`, `make docs/serve`).

| Path | |
|---|---|
| [`gems/mankai-jobs`](gems/mankai-jobs) | Job model, enqueuer, runner, retry policy, callbacks, resumable steps, middleware, events, recurring tasks, test helpers, Hanami provider and CLI, plus memory, inline and async backends |
| [`gems/mankai-jobs-sql`](gems/mankai-jobs-sql) | SQL database backend (PostgreSQL, MySQL, MariaDB, SQLite) with worker, dispatcher, scheduler and supervisor processes |
| [`gems/mankai-cache`](gems/mankai-cache) | The cache component (`read`, `write`, `fetch`, versions, counters), a template helper, events, Hanami provider, plus memory, file and null stores |
| [`gems/mankai-cache-sql`](gems/mankai-cache-sql) | SQL store (PostgreSQL, MySQL, MariaDB, SQLite) with oldest-first expiry by age, size and entry count |
| [`gems/mankai-sockets`](gems/mankai-sockets) | Websocket endpoint, channels, validated frame protocol, dry-system provider, browser client and memory backend |
| [`gems/mankai-sockets-sql`](gems/mankai-sockets-sql) | SQL backend (PostgreSQL, MySQL, MariaDB, SQLite) carrying broadcasts between processes, with polling listener and retention trimming |
| [`examples/demo_app`](examples/demo_app) | A Hanami 3 app (Postgres) using the jobs gems, the cache and websockets, with a slice, a mailer job, locale capture, a cached page part and a chat page |

Other backends (such as a future `mankai-jobs-redis`) include `Mankai::Jobs::Backend` and expose a factory, as `Mankai::Jobs::SQL.backend(...)` does. See [Writing a backend](gems/mankai-jobs#writing-a-backend-such-as-mankai-jobs-redis).

## Quick start

Add the gems you need. The jobs and sockets gems go in the `:cli` group, so their `hanami`
commands are available:

```ruby
# Gemfile
gem "mankai-jobs", group: [:default, :cli]
gem "mankai-jobs-sql", group: [:default, :cli]
gem "mankai-cache"
```

Register a provider for each feature:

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

```bash
bundle exec hanami jobs install && bundle exec hanami db migrate
bundle exec hanami jobs start   # the worker; add it to Procfile.dev
```

Then enqueue from any component:

```ruby
include Deps["queue.enqueuer"]

enqueuer.call("jobs.send_welcome", user_id: user.id)
```

The [installation guide](docs/get-started/installation.md) covers every gem, the database settings
and websockets.

## Development

```bash
make deps      # install the root bundle and the demo app's bundle
make lint/all  # RuboCop in each package, plus ShellCheck
make test/all  # every gem's specs (SQL gems on SQLite) and the browser client's tests
```

Run `make` to list every target. [docs/development.md](docs/development.md) covers the per-gem test
targets, other databases, the Docker database matrix, the demo app, the docs site and the release
process. Design rules are in [PRINCIPLES.md](PRINCIPLES.md), and contribution guidelines in
[CONTRIBUTING.md](CONTRIBUTING.md).
