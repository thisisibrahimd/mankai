# Design

## Context

Phase 1 and 2 give the engine:
- signals (addressed to one workflow, buffered)
- futures and scopes
- atomic commits on the jobs database
- `mankai.workflows.*` notifications

mankai-jobs recurring tasks are static (`Mankai::Jobs::Recurring`, from config at boot) and use
fugit for cron.

## Goals / Non-Goals

**Goals:**

- Deliver an event to every matching run in the transaction that stores it.
- Keep matching outside replay, but keep the outcome deterministic by recording every delivered
  event in history.

**Non-Goals:**

- Buffering events for subscriptions that don't exist yet. Signals cover that case.
- Outbound delivery to brokers or HTTP. That's an activity's job, and the DSL ships one.
- Backfilling missed schedule runs.

## Decisions

- **Tables:**

  | Table | Columns |
  |---|---|
  | `workflow_inbound_events` | `id` (the intake's own ULID), `source`, `event_id`, `type`, `event` (JSON), `received_at`; unique `(source, event_id)`, index `(received_at)` |
  | `workflow_subscriptions` | `id` (`sub` + ULID), `run_id` (null for start subscriptions), `slice`, `workflow_type`, `event_type`, `source`, `matcher`, `filter`, `correlation`, `wait_seq`, `created_at`; index `(event_type)` |
  | `workflow_schedules` | `id` (`sch` + ULID), `slice`, `name` (unique, slice-qualified e.g. `"billing:nightly"`), `workflow_type`, `input`, `trigger`, `next_at`, `last_run_id`, `paused` |

- **How the intake works (Sequel DSL only, zero `Sequel.lit`):**
  1. Validate the `CloudEvent` (`Data.define` with `dup.freeze`, `dry-schema` key-presence checks,
     max byte size and extension cap) and insert with `insert_conflict(:ignore)` (or
     `on_duplicate_key_update` on MySQL); a duplicate returns the stored event.
  2. Select candidate subscriptions by `event_type` (bounded by a configurable per-event fan-out
     cap so one event cannot exhaust DB locks), locking each candidate run's open-run row in
     `workflow_id` order, to avoid deadlocks.
  3. Evaluate the matchers in Ruby (regex filters compiled with Ruby's per-regexp `timeout:` to
     prevent ReDoS; `path` traversal uses `hash.key?` so `false`/`nil` match accurately). For each
     match, append `EventReceived(subscription_id, event)` and enqueue a task.
  - **Cost:** linear in the subscriptions for that event type. That's documented. Very hot event
    types should use correlation keys, and a later version can index the first correlation value.
- **Strategies are evaluated in workflow code.** `wait_for_events` creates one subscription per
  filter and records them as one command. The decision whether `all`, `any` or `until` is
  satisfied is made by replayable workflow code over the `EventReceived` events, so it's
  deterministic. `until` given as an expression is a Ruby block evaluated inside the workflow's
  determinism guards, capped by a configurable `max_wait_events` ceiling so an unmet `until:`
  cannot grow history unboundedly.
- **Quorum waits use the same path.** `count:` with `any:` (bounded by `max_quorum_count`) is
  satisfied over the recorded `EventReceived` events by workflow code, like the other strategies,
  so it needs no new column in `workflow_subscriptions`. Intake deduplication by `(source,
  event_id)` keeps one delivery from counting twice, and a timed-out quorum ends like any other
  wait.
- **Correlation without an expected value.** The first matched event's extracted value is
  recorded in `CorrelationStarted`. In the same task, the sibling subscriptions' `correlation`
  columns are updated to that value. An event for another value that arrives between the first
  match and that update is matched against the old row. The workflow code then discards it,
  because it re-checks the correlation, and it doesn't consume the wait.
- **Matchers** are registered by name in the provider (`matchers: {"jq" => JqMatcher.new}`),
  implementing the duck-typed contract `#match?(event, filter)` and `#extract(event, path)` as
  stateless, thread-safe, pure functions (no SQL/network/disk I/O inside the intake transaction).
  The `matcher` column is checked against that map, so a stored name never becomes a constant.
  Declared start subscriptions validate their matcher name at boot (`ConfigurationError`); stored
  subscriptions referencing a removed matcher are skipped at intake with a structured error log
  rather than querying the DB at boot.
- **Schedules & lifecycle (principles 1, 7, 9 & 18):**
  - `mankai-workflows.gemspec` declares `fugit` directly as a runtime dependency (never relying on
    `mankai-jobs`'s transitive dependency).
  - **Zero DB queries in `ProviderSource#start`:** `start` validates declared `schedules` and
    `start_subscriptions` in pure Ruby only (cron syntax via `fugit`, positive `every:`/`after:`,
    `overlap:` in `%i[skip allow]`, `workflow:` in the registered allowlist, input schema, valid
    matcher names) raising `Mankai::Workflows::ConfigurationError`.
  - **Slice-scoped sync & explicit pruning:** Schedule names are slice-qualified (`"billing:nightly"`
    in slice `billing`). On the first `mankai.workflows.schedule_tick` per worker process (fork-safe
    via `@synced_pid != Process.pid`), the worker performs a **non-destructive upsert** of the
    loaded slice(s)' declared schedules (`INSERT ... ON CONFLICT DO UPDATE`, preserving `paused` and
    `last_run_id`)—never deleting rows automatically so `HANAMI_SLICES` workers and rolling deploys
    cannot delete other slices' or newer deploys' schedules. If a tick encounters a DB row owned by
    a loaded slice that is no longer in config, it logs a structured warning advising
    `hanami workflows schedules sync --prune` and skips firing it. `hanami workflows schedules sync
    [--prune]` and `client.sync_schedules(prune: false)` expose explicit reconciliation.
  - `cron` and `every`: `mankai.workflows.schedule_tick` runs every 10 seconds, claiming due
    schedules with Sequel's `for_update.skip_locked` (on SQLite, advising `busy_handler_timeout`
    via structured warning rather than mutating the connection), starting runs, and advancing
    `next_at` with `fugit`.
  - `after`: when a run closes, a matching schedule's `next_at` is set to `closed_at + after`, in
    the run's close transaction.
  - `overlap`: defaults to `:skip` and applies to `cron` and `every`, not `after` or `on`. When a
    due schedule's last run is still open, the tick advances `next_at` without starting a run and
    starts no catch-up run later. `overlap: :allow` starts the next run on time.
  - `on`: stored as a start subscription (upserted on worker sync / explicit `sync_schedules`).
- **Notifications (principle 13):** All events are registered up front in `ProviderSource#prepare`
  under `mankai.workflows.*`, emitted after commit with no raw secrets/PII:
  `mankai.workflows.event.received`, `mankai.workflows.event.emitted`,
  `mankai.workflows.correlation.started`, `mankai.workflows.correlation.completed`,
  `mankai.workflows.schedule.triggered`, and `mankai.workflows.schedule.skipped`.
- **Retention:** `mankai.workflows.event_cleanup` deletes inbound events older than the
  deduplication window (default 7 days).

## Risks / Trade-offs

- [Matching cost & lock fan-out for popular event types] → Correlation keys, configurable per-event
  candidate fan-out cap, a measured benchmark in the docs, and a later index on correlation values.
- [Event intake joins the caller's transaction] → Webhook handlers emit in their own transaction.
  The docs show the pattern.
- [Schedule sync lifecycle (principle 9/7 trade-off)] → Boot runs zero DB queries; workers upsert
  non-destructively on first tick and skip stale rows, while destructive deletion requires
  explicit `hanami workflows schedules sync --prune`.
- [Schedules lag by up to 10 seconds] → Documented; the tick interval is configurable.
- [Overlapping time-based runs] → `overlap: :skip` by default for `cron` and `every`, with
  `overlap: :allow` as an explicit opt-in. Skipped ticks never produce catch-up runs.

## Migration Plan

An additive, editable, idempotent migration via `hanami workflows install --upgrade` (validating
`table_prefix` against `/\A[a-z_][a-z0-9_]*\z/`). `mankai-workflows-sql`'s `Hanami::Diagnostics`
is extended for the three Phase 3 tables. Schedules start once workers boot or `hanami workflows
schedules sync` runs.
