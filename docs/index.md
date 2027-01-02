<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/mankai-wordmark-light.svg">
    <img src="assets/logo/mankai-wordmark.svg" alt="Mankai" width="320">
  </picture>
</p>

# Mankai

Mankai adds background jobs, caching, and WebSockets to [Hanami](https://hanamirb.org) 3 apps. You
add each feature the way you add anything else to Hanami: register a provider, inject the component
with `Deps`, and call it. Each feature works on its own, and you choose where its data lives: in
memory, in files, or in your app's SQL database.

Mankai is a set of community gems, separate from the Hanami project. The name comes from 満開
(*mankai*), "full bloom."

## Start here

If you're new to Mankai, or to background jobs, caching, or WebSockets, follow these steps in
order. You don't need experience with Rails or Active Job.

1. Read [Core concepts](explanation/concepts.md) to learn what jobs, a cache, and WebSockets are,
   and when to use each.
2. Follow [Install Mankai](get-started/installation.md) to choose the gems you need and register
   their providers.
3. Follow the tutorial for the feature you need:
    - [Run your first background job](get-started/tutorials/first-job.md)
    - [Cache your first view fragment](get-started/tutorials/first-cache.md)
    - [Add your first WebSocket channel](get-started/tutorials/first-websocket.md)
    - [Run your first workflow](get-started/tutorials/first-workflow.md)

After a tutorial, read the [guides](guides/index.md) for the feature you use. Before you ship, read
[Deploy to production](guides/production/deploy.md). To look up a setting, result, event, or
command, use the [reference](reference/jobs/index.md). If something fails, see
[Troubleshoot](guides/production/troubleshooting.md).

## How the docs fit together

The site has five sections. Each one answers a different kind of question:

| Section | What it contains | Read it when you want to |
|---|---|---|
| [Get started](get-started/installation.md) | Installation and four tutorials | Get one feature working, step by step |
| [Guides](guides/index.md) | Task-focused how-to pages for each feature, plus deploying and troubleshooting | Complete a specific task in a real app |
| [Reference](reference/jobs/index.md) | One page per gem, plus [Compatibility](reference/compatibility.md) | Look up an exact setting, result, event, or command |
| [Explanation](explanation/concepts.md) | Core concepts, how each feature works, and the [design principles](explanation/principles.md) | Understand how and why Mankai works the way it does |
| [Contributing](contributing/index.md) | Contribution guidelines, development setup, and the security policy | Change, test, or release the gems |

## Gems

Each feature comes as a pair of gems. The *core gem* (`mankai-jobs`, `mankai-cache`,
`mankai-sockets`, or `mankai-workflows`) provides the feature's API, its Hanami provider, and
lightweight backends that keep data in memory or in files. The *SQL gem* (the core gem's name plus
`-sql`) adds a backend or store that keeps data in your app's database, so several processes and
servers can share it. `mankai-id` stands alone: it generates and parses ids, and has no Hanami
dependency.

The following table lists the nine gems:

| Gem | What it does |
|---|---|
| [`mankai-id`](reference/id/index.md) | Generates and parses lowercase ULIDs and prefixed ids, such as `run_01m97z4a80cvee2qxk7qncpq03`. |
| [`mankai-jobs`](reference/jobs/index.md) | Runs work outside the request: define jobs, enqueue them, retry failures, and schedule recurring tasks. |
| [`mankai-jobs-sql`](reference/jobs-sql/index.md) | Stores jobs in your database and runs them in separate worker processes. |
| [`mankai-cache`](reference/cache/index.md) | Stores expensive results and view fragments under a key, in memory or in files. |
| [`mankai-cache-sql`](reference/cache-sql/index.md) | Stores cache entries in your database, so every process and server shares them. |
| [`mankai-sockets`](reference/sockets/index.md) | Pushes messages from the server to the browser over WebSocket connections. |
| [`mankai-sockets-sql`](reference/sockets-sql/index.md) | Carries broadcasts between processes through your database. |
| [`mankai-workflows`](reference/workflows/index.md) | Runs durable, event-sourced workflows with activities, timers, signals, and queries on top of `mankai-jobs`. |
| [`mankai-workflows-sql`](reference/workflows-sql/index.md) | Stores workflow runs, event histories, activities, and timers in your SQL database. |

The [demo app](https://github.com/thisisibrahimd/mankai/tree/main/examples/demo_app) is a Hanami 3
app that uses jobs, the cache, WebSockets, and workflows together.

## Choose only the features you need

Each feature is independent, so install only the pairs of gems you need:

- To move slow work out of a request, use jobs.
- To reuse an expensive result, use the cache.
- To push a message from the server to the browser, use WebSockets.
- To coordinate long-running multi-step flows with durable timers and signals, use workflows (requires jobs).

Start with the core gem. Add the SQL gem when the feature's data must survive a restart or be shared
between processes.

## Requirements

Mankai needs the following:

- Ruby 3.3 or later.
- A Hanami 3 app. Hanami 3.1 or later reloads code in job workers.
- For the SQL gems, `hanami-db` with PostgreSQL, MySQL, MariaDB, or SQLite.
- For WebSockets, Puma or another Rack server that supports full hijack, which lets the app take
  over the connection's socket.

For the versions that CI tests, see [Compatibility](reference/compatibility.md).

## Contribute

To change, test, or release the gems, see [Development](contributing/development.md).
