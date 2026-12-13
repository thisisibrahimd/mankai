# Design

## Context

`Mankai::Sockets::SQL::Listener` runs one polling thread per serving process. Each tick it reads
`max(id)` as the tick's mark, then fetches up to `batch_size` rows with `id > @last_id` on the
watched stream hashes, ordered by id. It delivers each row and moves `@last_id` to the row's id.
`@watched_from` records, per stream hash, the mark at which the stream started being watched, so
rows from before the subscribe are never replayed.

The table has an index on `[stream_hash, id]`. Publishes are single-row inserts on the caller's
connection, inside the caller's transaction (see proposal.md, Why).

## Goals / Non-Goals

**Goals:**

- Deliver rows that commit after higher ids on the same or other streams were already delivered,
  when the commit comes within `late_commit_window` seconds of the insert.
- Keep the per-poll cost close to today's: one index-only id scan plus one payload fetch for new
  rows.
- Keep at-most-once delivery and the no-replay rule.

**Non-Goals:**

- Exact delivery for transactions of any length. That needs database-specific visibility
  information, such as PostgreSQL snapshots, and the backend has to stay portable.
- Ordering by id. Subscribers receive late rows when they commit.
- Changes to the table or migration.

## Decisions

### Re-read a window of ids, bounded by a mark taken `late_commit_window` seconds ago

Ids come from a sequence (PostgreSQL) or `AUTO_INCREMENT` (MySQL, MariaDB) and increase with each
single-row insert. A row inserted after a poll therefore has a higher id than that poll's mark,
even if it commits much later. The listener keeps the marks of recent ticks with their monotonic
times. Each tick, the window floor is the newest mark at least `late_commit_window` seconds old.
Any row whose transaction committed within the window of its insert has an id above that floor.

The read floor is `min(window floor, @last_id)`. `@last_id` keeps its current meaning: the highest
id up to which every watched row has been fetched. The window can never skip rows that committed
in time but haven't been fetched yet because of `batch_size`.

Alternatives considered:

- **Gap tracking.** Record the ids missing between polled rows and re-check them until they appear
  or time out. Polls filter by watched stream, so most gaps are rows of unwatched streams. Telling
  them from uncommitted rows means scanning every stream's ids, which costs more than the window
  and keeps more state.
- **PostgreSQL commit visibility** (`pg_current_snapshot()`, `xmin`). Exact on PostgreSQL, but
  MySQL and MariaDB still need another mechanism, so it would add a second code path rather than
  replace this one.
- **Time window on `created_at`.** `created_at` comes from the publisher's clock, so clock skew
  between servers would shift the window. It also isn't indexed. Marks use only the listener's own
  monotonic clock and the id index.

### Two-phase read: ids first, payloads only for new rows

Each tick selects `id, stream_hash` for watched hashes with `id > read floor`, through the
`[stream_hash, id]` index. It drops ids already delivered and ids at or below the stream's
`@watched_from`. It then fetches the remaining rows (at most `batch_size`, by id) with their
payloads. Re-reading the window costs ids, not payloads.

### Remember delivered ids until they fall below the read floor

A `Set` of delivered ids above the read floor prevents duplicates while rows stay in the window.
Each tick prunes ids at or below the floor. Its size is bounded by the watched rows published within
the window.

### Default `late_commit_window` of 5 seconds

Request and job transactions that broadcast are usually short. Five seconds covers slow requests
with little re-read cost: at 100 watched messages per second, each poll re-reads about 500 ids.
Apps with longer transactions can raise it. On SQLite, writers are serialized and commit in id
order, so the window has no effect there beyond the re-read.

## Risks / Trade-offs

- [A transaction stays open longer than the window] → Its broadcast can still be lost. The
  README states the limit and how to raise it. Delivery stays at most once.
- [A PostgreSQL sequence with `CACHE` greater than 1] → Sessions hand out ids from separate blocks,
  so a later insert can get a lower id than the mark, and the window guarantee doesn't hold. The
  migration creates the sequence with the default cache of 1. The README says not to change it.
- [Heavy traffic on watched streams] → The id scan grows with messages per window. It's index-only,
  and lowering `late_commit_window` reduces it. The design notes the cost in the README.
- [Out-of-order delivery] → Messages can arrive with a lower `stream_id` than one already received.
  The spec states it, and the browser client only records the last id it saw.

## Migration Plan

No schema change. Deploying updates the listener in place. Rolling back restores the old polling;
nothing is stored by the new code.
