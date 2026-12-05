<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/mankai-wordmark-light.svg">
    <img src="assets/logo/mankai-wordmark.svg" alt="Mankai" width="320">
  </picture>
</p>

# Mankai

Jobs, caching and more for [Hanami](https://hanamirb.org). Community gems, not made by the Hanami
team, that bring the stack to full bloom (満開, *mankai*).

Mankai plugs into a Hanami app through its own extension points: providers
(`register_provider(:cache, from: :mankai_cache)`), `Deps[...]`, slices, view helpers and `hanami`
CLI commands. Jobs and the cache are container components, enqueuing returns a `Result`, and storage
is a backend or store you choose.

## Start here

New to Mankai, or new to background jobs, caching or websockets? Follow the learning path in order:

1. [Core concepts](concepts.md): what a job, a cache and a websocket are, and when to use each. No
   Rails or Active Job experience needed.
2. [Install Mankai](get-started/installation.md): choose the gems you need and register their
   providers.
3. Pick the tutorial for the problem you have:
   - [Run your first background job](tutorials/first-job.md)
   - [Cache your first page fragment](tutorials/first-cache.md)
   - [Add your first websocket channel](tutorials/first-websocket.md)

After a tutorial, read the [guides](guides/index.md) for the decisions and failure modes you
meet in a real app, and [Deploy to production](deploying.md) before you ship. Use the gem pages as
the reference for every setting, result, event and CLI command, and
[Troubleshooting](troubleshooting.md) when something goes wrong.

## Gems

The monorepo contains six gems:

| Gem | What it does |
|---|---|
| [`mankai-jobs`](jobs/index.md) | Background jobs: job model, enqueuer, runner, retry policy, callbacks, resumable steps, middleware, events, recurring tasks, test helpers, Hanami provider and CLI, plus memory, inline and async backends |
| [`mankai-jobs-sql`](jobs-sql/index.md) | SQL jobs backend (PostgreSQL, MySQL, MariaDB, SQLite) with worker, dispatcher, scheduler and supervisor processes |
| [`mankai-cache`](cache/index.md) | Cache component (`read`, `write`, `fetch`, versions, counters), a template helper, events, Hanami provider, plus memory, file and null stores |
| [`mankai-cache-sql`](cache-sql/index.md) | SQL cache store (PostgreSQL, MySQL, MariaDB, SQLite) with oldest-first expiry by age, size and entry count |
| [`mankai-sockets`](sockets/index.md) | Websocket endpoint, channels, validated frame protocol, provider, browser client and memory backend |
| [`mankai-sockets-sql`](sockets-sql/index.md) | SQL websocket backend (PostgreSQL, MySQL, MariaDB, SQLite) carrying broadcasts between processes, with polling listener and retention trimming |

The [`examples/demo_app`](https://github.com/thisisibrahimd/mankai/tree/main/examples/demo_app) is a
Hanami 3 app that uses the jobs, cache and websockets gems together.

## Do I need all of them?

No. Each feature is independent:

- Use jobs to move slow work out of a request.
- Use the cache to reuse an expensive result.
- Use websockets when the server must push a message to the browser.

You can install one pair of gems and ignore the rest. The core gem and its SQL gem are a pair: the
core gem provides the API and lightweight backends, and the SQL gem adds shared, durable storage and
background processes.

## Requirements

- Ruby 3.3 or later and a Hanami 3 app (3.1+ for code reloading in job workers).
- For the SQL gems, `hanami-db` with PostgreSQL, MySQL, MariaDB or SQLite.
- Puma, or another server with Rack full hijack, for websockets.

[Compatibility](compatibility.md) lists the tested versions.

## Development

The gems and the docs live in one monorepo. See [Development](development.md) for the test commands,
the database matrix and the release process. Design rules are in [Principles](principles.md).
