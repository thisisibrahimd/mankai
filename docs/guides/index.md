# Guides

These guides help you use Mankai in a real Hanami app after a tutorial gets one feature working.
Each guide covers one task. For how a feature works, see the explanation pages linked in each
section. For every setting, result, event, and command, see the reference page for the gem.

## Jobs

Run slow or unreliable work outside the request. To learn how jobs work first, see
[How jobs work](../explanation/jobs.md).

- [Define and enqueue jobs](jobs/defining-and-enqueuing.md)
- [Make jobs reliable](jobs/reliability-and-operations.md)
- [Schedule and monitor jobs](jobs/schedule-and-monitor.md)
- [Run jobs on the SQL backend](jobs/sql-backend.md)
- [Test jobs](jobs/testing.md)

For every jobs setting, see the [`mankai-jobs` reference](../reference/jobs/index.md) and the
[`mankai-jobs-sql` reference](../reference/jobs-sql/index.md).

## Cache

Reuse expensive results and view fragments. To learn how the cache works first, see
[How the cache works](../explanation/cache.md).

- [Cache data and views](cache/usage.md)
- [Choose a store and serializer](cache/stores.md)
- [Share the cache with the SQL store](cache/sql-store.md)
- [Test the cache](cache/testing.md)

For every cache setting, see the [`mankai-cache` reference](../reference/cache/index.md) and the
[`mankai-cache-sql` reference](../reference/cache-sql/index.md).

## WebSockets

Push messages from the server to the browser. To learn how WebSockets work first, see
[How WebSockets work](../explanation/websockets.md).

- [Build channels and broadcast](sockets/channels.md)
- [Authenticate connections](sockets/authentication.md)
- [Use the browser client](sockets/browser-client.md)
- [Broadcast across processes](sockets/sql-backend.md)
- [Run and test WebSockets](sockets/operations.md)

For every WebSockets setting, see the [`mankai-sockets` reference](../reference/sockets/index.md)
and the [`mankai-sockets-sql` reference](../reference/sockets-sql/index.md).

## Workflows

Orchestrate durable multi-step flows with activities, timers, signals, and queries. To learn how
replay works first, see [How workflows work](../explanation/workflows.md).

- [Define and start workflows](workflows/define.md)
- [Write activities and retries](workflows/activities.md)
- [Use signals and queries](workflows/signals-and-queries.md)
- [Keep workflows deterministic](workflows/determinism-and-versioning.md)
- [Test workflows and replay histories](workflows/testing.md)
- [Operate and monitor workflows](workflows/operations.md)

For every workflows setting, see the [`mankai-workflows` reference](../reference/workflows/index.md)
and the [`mankai-workflows-sql` reference](../reference/workflows-sql/index.md).

## Production

Run your app with Mankai in production, and fix common errors.

- [Deploy to production](production/deploy.md)
- [Troubleshoot](production/troubleshooting.md)
