# Design

## Context

- Worker processes are `Processes::Worker < Poller`. `Poller#work` calls `poll` and sleeps on a
  `Runtime::Sleeper` for the delay that `poll` returns. `Sleeper#wake_up` already ends a sleep early;
  the thread pool uses it when a job finishes.
- Four `Store` paths insert into the ready table: `dispatch` (enqueue, due scheduled jobs and
  `Admin#retry_failed`), `dispatch_limited`, `unblock_next` and `release_claims`.
- Enqueues run on the app's `Sequel::Database` and join the caller's transaction by default
  (`in_transaction: :join`). With `silence_polling`, workers poll through a second
  `Sequel::Database` that `Factory.quiet_copy` builds.
- PostgreSQL merges identical notifications (same channel and payload) sent in one transaction, and
  delivers notifications only on commit. Committing a transaction that sent `NOTIFY` takes a
  database-wide lock, which serialises those commits.
- SQLite's `PRAGMA data_version` changes when any *other* connection commits, including connections
  in other processes. `sqlite3_update_hook` sees only its own connection.
- MySQL and MariaDB have no notification mechanism a client can use without replication
  privileges (binlog streaming), and no maintained Ruby binlog client exists.

## Spike: SQLite `data_version`

A forked child wrote to a SQLite file while the parent read `PRAGMA data_version` on its own
connection (sqlite3 gem 2.10, WAL and rollback-journal modes):

| Event | WAL | Rollback journal |
|---|---|---|
| Another process commits | changes | changes |
| Another process rolls back | no change | no change |
| Another process's transaction is open, uncommitted | no change | no change |
| Another connection in the same process commits | changes | changes |
| The reading connection itself writes | no change | no change |
| A `BEGIN IMMEDIATE` transaction that writes nothing commits | no change | no change |

So the value changes only on another connection's commit, in both modes. The last row matters:
an idle worker's claim query runs in an immediate transaction that writes nothing, so idle workers
don't wake each other in a loop. Heartbeats and a busy worker's own claims and finishes do change
it, which wakes idle workers for one extra claim query each; that's allowed (spurious wake-ups).

## Goals / Non-Goals

**Goals:**

- One wake-up interface with interchangeable mechanisms, chosen once at boot.
- No change to how jobs are claimed: a wake-up only ends a worker's sleep early, and the claim query
  with `SKIP LOCKED` stays the single source of truth.
- No migration, and no change for MySQL and MariaDB apps beyond in-process wake-ups.

**Non-Goals:**

- Carrying job data in notifications.
- Waking dispatchers or schedulers.
- Exactly-once wake-ups: duplicate and spurious wake-ups are allowed, because they cost one cheap
  claim query.

## Decisions

### A notifier per worker process, behind one interface

`Mankai::Jobs::SQL::Wakeup` holds the mechanisms. Each has two halves:
- a *signal*, called by `Store` when jobs become ready
- a *listener*, started by a worker at boot, which calls a block with the queue names it hears about
  and reports whether it is healthy

Mechanisms:

| Mechanism | Signal | Listener |
|---|---|---|
| `Wakeup::Notify` (PostgreSQL with `pg`) | `SELECT pg_notify(?, ?)` with bound channel and payload, in the writing transaction | a thread running Sequel's `Database#listen` with `loop:` on a dedicated connection |
| `Wakeup::DataVersion` (SQLite) | nothing beyond the commit itself | a thread reading `PRAGMA data_version` every 50 ms on a dedicated connection; a change wakes the worker for all queues |
| `Wakeup::Local` (all databases) | after commit, wakes listeners registered on the same backend | registers on a hub that the backend owns |
| none (`wakeup: :poll`, MySQL, MariaDB, other PostgreSQL adapters) | — | — |

The factory always adds `Local` to the database's mechanism, because in-process wake-ups work
everywhere. `Local`'s hub is an instance that the factory builds once per backend and hands to the
store and to each worker, not a class-level registry (principle 2): workers and enqueues in one
process share it because they share the backend component. *Alternative:* one class per database with branching inside. Rejected: each mechanism
needs its own thread and connection handling, and tests can swap one in isolation.

### Making jobs ready in one place

A private `Store#make_ready(records, now)` inserts the ready rows and signals once with the distinct
queue names. The four paths call it, so `dispatch` signals once per batch, not once per job.
`release_claims` and `unblock_next` move one job per transaction, so they signal once per job.
*Alternative:* signal from each path. Rejected: a fifth path added later would forget to signal, and
the requirement "every path to ready wakes workers" would silently break.

### Transactions

- `Notify` runs `pg_notify` inside the transaction that inserts the rows. PostgreSQL delivers it on
  commit and drops it on rollback. Identical payloads in one transaction merge, so a transaction that
  dispatches the same queues twice sends one notification.
- `Local` registers a `Sequel::Database#after_commit` hook on the writing database. Outside a
  transaction, Sequel runs it at once.
- The channel is `"#{table_prefix}ready"`, passed to `pg_notify` as a string, so no identifier
  quoting is needed on the signal side. `listen` quotes it.

### Payload and filtering

The payload is the sorted, comma-separated queue names. If it would exceed 7,000 bytes (PostgreSQL's
limit is 8,000), it is empty, which means "any queue". A listener wakes its worker only when a named
queue matches the worker's queue list, reusing the matching rules of `Store#claim` (exact names,
`prefix*`, `*`). `DataVersion` can't tell which queues changed, so it always wakes.

### Polling intervals

`Worker#poll` returns `fallback_polling_interval` when the worker is idle and its listener is
healthy, and `polling_interval` otherwise. `Local` alone doesn't count as healthy, because it can't
see other processes. So on MySQL, MariaDB and with `wakeup: :poll`, workers keep `polling_interval`,
as the spec requires.

### Listener connections

`Notify` and `DataVersion` open a single-connection `Sequel::Database` from the gateway's options,
without the app's loggers, like `Factory.quiet_copy`. They don't take a connection from the pool,
so the existing "threads + 2" pool warning stays correct. They open it after fork, in `Worker#boot`,
and close it in `Worker#shutdown`.

Listeners run only in worker processes, which never fork. The supervisor must not start one: a
thread inside the database while the supervisor forks leaves the child with a copy of a held
connection lock, the hang that the supervisor's fork lock fixed. Its timers are the only database
threads it has, and they take that lock.

On an error, the listener publishes `wakeup_lost`, marks itself unhealthy, and reconnects with
backoff (1, 2, 4… up to 30 seconds), publishing `wakeup_restored` when it succeeds. `Database#listen`
uses a 1-second `timeout` so the thread notices shutdown.

### Choosing the mechanism

`Factory` chooses at build time: `wakeup: :poll` → none. Otherwise, PostgreSQL with the `pg` adapter
→ `Notify`, PostgreSQL with another adapter → none plus a boot warning, SQLite → `DataVersion`,
anything else → none. *Alternative:* an option to pick a mechanism by name. Rejected for now: only
one mechanism makes sense per database, and `:poll` covers turning it off.

## Risks / Trade-offs

- [`NOTIFY` serialises commits under heavy enqueue load] → One notification per batch, not per job,
  and `wakeup: :poll` turns it off. The README documents the trade-off.
- [PgBouncer in transaction pooling mode drops `LISTEN`] → The listener connects with the gateway's
  URL. Apps behind such a pooler set `wakeup: :poll`, or point the backend at a direct connection.
  The deploy guide covers it.
- [Every worker wakes on every enqueue for its queues] → Each runs one `SKIP LOCKED` claim. Workers
  that find nothing go back to sleep. That's still far fewer queries than polling every 0.1 s.
- [`data_version` behaves differently in rollback-journal mode, or misses a replaced database file]
  → A spike task checks WAL and rollback-journal mode across processes before the watcher is built.
  Fallback polling catches anything missed.
- [One extra connection per worker process on PostgreSQL and SQLite] → Documented next to the
  pool-size guidance.
- [A listener thread dies silently] → It rescues every error into the lost/reconnect path, and the
  worker falls back to `polling_interval` whenever the listener isn't healthy.

## Migration Plan

- No schema changes. Deploying the new version enables wake-ups on PostgreSQL (`pg`) and SQLite.
- Rollback: set `wakeup: :poll`, or deploy the previous version. Old and new processes can run side
  by side: old workers ignore notifications and keep polling.
