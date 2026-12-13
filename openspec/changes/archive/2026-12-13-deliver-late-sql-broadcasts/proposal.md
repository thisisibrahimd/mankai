# Proposal

## Why

The SQL socket backend's listener polls for rows with an id above the highest id it has seen.
Publishes join the caller's transaction, so on PostgreSQL, MySQL and MariaDB a row can get a lower
id than a row that commits before it. Once the listener has polled the higher id, the lower one is
never read, and the broadcast is lost even though it committed. This happens under ordinary
concurrent publishing, such as two requests that broadcast inside their transactions, not only
on failures. The at-most-once guarantee was meant to rule out replays and retries, not to drop
committed messages.

## What Changes

- The listener re-reads a short window of recent ids on each poll and delivers rows it hasn't
  delivered yet, so a broadcast whose transaction commits late still arrives.
- A new backend option, `late_commit_window`, sets how long a transaction can stay open after
  inserting its message and still have it delivered. The default is 5 seconds.
- Messages that commit out of id order are delivered in commit order, so subscribers can receive
  them out of id (`stream_id`) order. The browser client already handles this.
- A transaction that stays open longer than the window can still lose its broadcast. Delivery
  stays at most once: no replays of rows from before a stream was watched, and no retries.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `sockets-sql/backend`: the listening requirement covers rows that commit after higher ids were
  polled, and the backend options gain `late_commit_window`.
- `sockets-sql/delivery`: states that committed messages are delivered even when they commit out of
  id order within the window, and that delivery order follows commit order, not id order.

## Impact

- Code: `Mankai::Sockets::SQL::Listener` (polling and the set of delivered ids),
  `Mankai::Sockets::SQL::Options` (the new option), and `Mankai::Sockets::SQL::Backend` (passing it
  to the listener).
- Database load: each poll reads the ids of watched rows in the window, through the existing
  `[stream_hash, id]` index, and fetches payloads only for rows it hasn't delivered. No migration.
- Memory: each process keeps the ids it delivered within the window.
- Docs: the mankai-sockets-sql README (options and the delivery section) and the sockets
  operations guide.
- No change to the wire protocol, the core mankai-sockets gem or the memory backend.
