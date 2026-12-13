# Tasks

## 1. Option

- [x] 1.1 Add `late_commit_window` (default 5, greater than zero) to `Mankai::Sockets::SQL::Options`, accepting Integers and Floats like `polling_interval`, and pass it from `Backend` to `Listener`. Verify with `options_spec.rb` cases for the default, a Float, and 0 raising `ConfigurationError` (`make test/sockets-sql`).
- [x] 1.2 Document `late_commit_window` in the options table of `gems/mankai-sockets-sql/README.md`. Verify `make docs/build` passes with `--strict`.

## 2. Window polling

- [x] 2.1 Keep recent tick marks with monotonic times in `Listener` and compute the read floor as `min(newest mark at least late_commit_window old, @last_id)`. Verify with a unit spec that uses an injected monotonic clock and checks that the floor holds while the window is young and advances once it has passed.
- [x] 2.2 Replace the single poll query with the two-phase read: ids and hashes above the read floor on watched hashes, minus delivered ids and ids at or below `@watched_from`, then payloads for at most `batch_size` new ids. Keep `@last_id` as the contiguous fetched position. Verify the existing `listener_spec.rb` and `backend_spec.rb` examples still pass, including no replay, digest collisions and rolled-back transactions.
- [x] 2.3 Track delivered ids in a `Set` and prune ids at or below the read floor each tick. Verify with a spec that a row re-read within the window is delivered once, and that the set empties after the window passes with no new rows.
- [x] 2.4 Add a backend spec for a late commit: transaction A inserts into `chat:1`, transaction B inserts and commits, the listener delivers B, then A commits. Expect both messages once, B before A. Use a second connection for A. Verify it fails on the current listener and passes with the change, with `make test/sockets-sql` on SQLite and with `DATABASE_URL` for PostgreSQL and MySQL (`make db/up`).
- [x] 2.5 Add a spec that a transaction committing after `late_commit_window` (with a short window, such as 0.2 seconds) isn't delivered after higher ids were delivered, so the limit is documented by a test.

## 3. Documentation

- [x] 3.1 Describe late commits in the mankai-sockets-sql README delivery section: the window, out-of-order `stream_id`s, the at-most-once limit for longer transactions, and keeping the sequence cache at 1 on PostgreSQL. Verify `make docs/build` passes.
- [x] 3.2 Add the option and the late-commit note to `docs/guides/sockets/sql-backend.md`, which lists the SQL backend's options and delivery guarantees. Verify `make docs/build` passes.
- [x] 3.3 Add a Fixed changelog fragment for mankai-sockets-sql. Verify `scripts/changelog-check origin/main` passes.

## 4. Integration

- [x] 4.1 Run the full database matrix (`make db/up`, `make test/matrix`) and `make test/all`, `make lint/all`. All pass.
- [x] 4.2 Run `openspec validate deliver-late-sql-broadcasts --strict`. It passes.
