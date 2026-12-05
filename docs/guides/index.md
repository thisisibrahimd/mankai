# Guides

The tutorials get one feature working. Guides cover the decisions, trade-offs and failure modes
you meet in a real Hanami app. Each feature has an overview, usage pages, and an operations or
testing page. The gem pages stay as the reference for every setting, result and CLI flag.

## How the docs fit together

| Section | Answers |
|---|---|
| [Get started](../concepts.md) | What are these tools, how do I install them, and how do I get one thing working? |
| Guides | How does it work, and how do I use it well? |
| Reference: [Jobs](../jobs/index.md), [Cache](../cache/index.md), [Sockets](../sockets/index.md) | What are the exact settings, results and commands? |
| [Principles](../principles.md) | Why is the gem designed this way? |

## Jobs

Move slow or unreliable work out of a request.

1. [How jobs work](jobs/overview.md): lifecycle, backends and the execution model.
2. [Define and enqueue jobs](jobs/defining-and-enqueuing.md): job classes, arguments, results and
   the enqueue API.
3. [Reliability and operations](jobs/reliability-and-operations.md): retries, uniqueness,
   transactions, recurring tasks, workers and events.
4. [Testing jobs](jobs/testing.md): unit tests, the memory backend and enqueue assertions.

## Cache

Reuse expensive results and page fragments.

1. [How the cache works](cache/overview.md): hits, misses and stores.
2. [Cache data and views](cache/usage.md): keys, versions, expiry, invalidation and the view helper.
3. [Stores and serialization](cache/stores.md): memory, file, SQL, and the serializer trade-offs.
4. [Testing the cache](cache/testing.md): test stores and assertions.

## Sockets

Push messages from the server to the browser.

1. [How sockets work](sockets/overview.md): connections, channels, streams and backends.
2. [Channels and broadcasting](sockets/channels.md): subscription, actions, streams and audiences.
3. [Authentication and the browser](sockets/authentication.md): identities, tokens, origins and
   the browser client.
4. [Operations and testing](sockets/operations.md): limits, separate processes, testing and a
   production checklist.

## SQL backends

Run the gems on your app's database, in one process or many.

- [Jobs SQL](sql/jobs.md): worker processes, dispatchers, schedulers, retention and delivery
  guarantees.
- [Cache SQL](sql/cache.md): a shared cache table and background expiry.
- [Sockets SQL](sql/sockets.md): broadcasts across processes with a polling listener.

## Going to production

- [Deploy to production](../deploying.md): processes, connection pools, websocket proxies and a
  checklist.
- [Troubleshooting](../troubleshooting.md): common errors and their fixes.

## Suggested reading order

Read the overview for the feature you use, then the usage page, then operations. If you only need a
setting, jump to the reference from the page you're on.
