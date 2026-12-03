<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/mankai-wordmark-light.svg">
    <img src="assets/logo/mankai-wordmark.svg" alt="Mankai" width="320">
  </picture>
</p>

# Mankai

Jobs, caching and more for [Hanami](https://hanamirb.org). Community gems, not made by the Hanami team, that bring the stack to full bloom (満開, *mankai*).

They plug into any Hanami app through its own extension points: providers (`register_provider(:cache, from: :mankai_cache)`), `Deps[...]`, slices, view helpers and `hanami` CLI commands. They are built the Hanami way: jobs and the cache are container components, enqueuing returns a `Result`, and storage is a backend or store you choose.

| Path | |
|---|---|
| [`gems/mankai-jobs`](gems/mankai-jobs) | Job model, enqueuer, runner, retry policy, callbacks, resumable steps, middleware, events, recurring tasks, test helpers, Hanami provider and CLI, plus memory, inline and async backends |
| [`gems/mankai-jobs-sql`](gems/mankai-jobs-sql) | SQL database backend (PostgreSQL, MySQL 8+, SQLite) with worker, dispatcher, scheduler and supervisor processes |
| [`gems/mankai-cache`](gems/mankai-cache) | The cache component (`read`, `write`, `fetch`, versions, counters), a template helper, events, Hanami provider, plus memory, file and null stores |
| [`gems/mankai-cache-sql`](gems/mankai-cache-sql) | SQL store (PostgreSQL, MySQL 8+, SQLite) with oldest-first expiry by age and size |
| [`examples/demo_app`](examples/demo_app) | A Hanami 3 app (Postgres) using the jobs gems and the cache, with a slice, a mailer job, locale capture and a cached page part |

Other backends (such as a future `mankai-jobs-redis`) include `Mankai::Jobs::Backend` and expose a factory, as `Mankai::Jobs::SQL.backend(...)` does. See [Writing a backend](gems/mankai-jobs#writing-a-backend-such-as-mankai-jobs-redis).

## Development

Run `make` to list the targets. The common ones:

```bash
make deps
```

```bash
make lint/all
```

```bash
make test/all
```

- `make deps` installs dependencies.
- `make lint/all` runs RuboCop in each package.
- `make test/all` runs every gem's specs, the SQL ones on SQLite.
- `make test/sql DATABASE_URL=...` and `make test/cache-sql DATABASE_URL=...` run the SQL gems' specs on another database.

**Linting.** Each package (each gem under `gems/`, and `examples/demo_app`) has its own `.rubocop.yml`: a pinned copy of [Hanakai's shared config](https://github.com/hanakai-rb/repo-sync/blob/main/rubocop/rubocop.yml), the one every Hanami, dry-rb and ROM gem uses. Each package is linted from its own directory, as a Hanakai gem repo is. `make lint/fix` applies safe autocorrections, and `make lint/config` refreshes the copies.

**The database matrix.** With Docker running:

```bash
make db/up
```

```bash
make test/matrix
```

```bash
make db/down
```

`db/up` starts the latest patch of PostgreSQL 16, 17, 18 and 19, and the latest two majors of MySQL and MariaDB. `test/matrix` runs both SQL gems' specs on each of them and on SQLite. Change the versions with `DB_POSTGRES_VERSIONS`, `DB_MYSQL_VERSIONS` and `DB_MARIADB_VERSIONS`, and see the URLs with `make db/list`. The mankai-jobs-sql specs pass on the list below; mankai-cache-sql has so far only run on SQLite:

- PostgreSQL 16.16, 17.12, 18.7 and 19.0
- MySQL 9.7.4 and 26.10.0
- MariaDB 12.3.4 and 13.1.2
- SQLite

`make test/demo` runs the demo app's specs, which need PostgreSQL (`DEMO_DATABASE_URL`, default `postgres:///demo_app_test`).
