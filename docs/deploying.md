# Deploy to production

This page lists what changes between `bin/dev` and production for each feature. It assumes you've
installed the gems and their SQL backends, as in [Install Mankai](get-started/installation.md).

## Processes

| Process | Command | Needed for |
|---|---|---|
| Web | `bundle exec hanami server` (Puma) | Every app; also serves websockets |
| Jobs worker | `bundle exec hanami jobs start` | The jobs SQL backend |

Run the worker from the same release, environment and settings as the web process. With a
`Procfile`:

```text
web: bundle exec hanami server
worker: bundle exec hanami jobs start
```

A systemd unit or a container works the same way. On `TERM` or `INT` the worker stops claiming jobs
and gives running ones `shutdown_timeout` seconds (default 5) to finish. Jobs still running after
that go back to ready and run again on the next worker, so keep jobs idempotent, or make long jobs
resumable. Give the process manager a stop timeout longer than `shutdown_timeout`. If a worker host
disappears without stopping, the supervisor marks its jobs failed; retry them with
`Hanami.app["queue.backend"].retry_failed(ids)`. See
[Reliability and operations](guides/jobs/reliability-and-operations.md).

The cache and the sockets SQL backend need no extra process. Their background work (cache expiry,
broadcast polling and trimming) runs on threads inside the processes that use them.

## Migrations

Run `bundle exec hanami db migrate` before the new release starts, as for any migration. After
upgrading `mankai-jobs-sql`, run `bundle exec hanami jobs install` in development first and commit
any new migration it writes.

## Database connections

Each process opens its own connection pool. Size `max_connections` on `DATABASE_URL` for the
busiest process:

- A jobs worker needs its thread count plus 2. With `silence_polling` (the default), polling uses a
  second pool of the same size.
- A web process with the sockets SQL backend needs Puma's threads, plus `executor_threads`
  (default 4) plus 1 for the listener. With `silence_polling`, the listener opens one more
  connection.

Check the total against your database's connection limit, multiplied by the number of processes.
The gems log a warning at boot when a pool looks too small.

For MySQL and MariaDB, keep `fractional_seconds=true` on the URL in every environment.

## Websockets

- **Use the SQL backend.** With `:memory`, a broadcast reaches only browsers connected to the
  process that sent it. Broadcasts from job workers, the console or another Puma process need
  `mankai-sockets-sql`.
- **Authenticate.** Remove `allow_anonymous` and set an authenticator. Session authentication needs
  `config.actions.sessions` with a secret of at least 64 bytes. Tokens need `token_secret` with at
  least 32 bytes. Keep both secrets in settings, not in code.
- **Configure origins.** `:same_origin` compares the `Origin` header with the request's URL. Behind
  a TLS-terminating proxy, the proxy must pass `X-Forwarded-Proto` and `Host` so the app sees the
  public URL, or list the origins explicitly: `config.allowed_origins = ["https://example.com"]`.
- **Pass upgrades through the proxy.** The proxy must forward the `Upgrade` and `Connection`
  headers on the endpoint's path, and allow idle connections longer than the heartbeat (15 seconds
  by default). The server also sends WebSocket pings to keep proxies from closing quiet
  connections.
- **Plan for limits.** `max_connections_per_identity` applies per process. Each open socket holds a
  file descriptor in the web process, so check the process's open-file limit.

To serve websockets from their own processes, see
[Operations and testing](guides/sockets/operations.md).

## Cache

- Use the SQL store when more than one process or server must share entries. The file store is per
  machine, and the memory store is per process.
- Set `max_age`, `max_entries` or `max_size` on the SQL store so the table can't grow without
  bound. See [Cache SQL](guides/sql/cache.md).
- Use `namespace` to share one table between apps, but remember that `clear` empties every
  namespace.

## Production checklist

- [ ] `hanami db migrate` runs before each release.
- [ ] A jobs worker runs next to every web deployment that uses the jobs SQL backend.
- [ ] Workers serve every queue your jobs use, including `mailers` if you deliver mail with jobs.
- [ ] Connection pools fit the database's connection limit.
- [ ] MySQL and MariaDB URLs have `fractional_seconds=true`.
- [ ] Websockets use the SQL backend and an authenticator, with origins that match the public URL.
- [ ] The proxy forwards websocket upgrades.
- [ ] You subscribe to failure events (`mankai.jobs.fail`) or set an `error_reporter`.
