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
  | `workflow_subscriptions` | `id` (`sub` + ULID), `run_id` (null for start subscriptions), `workflow_type`, `event_type`, `source`, `matcher`, `filter`, `correlation`, `wait_seq`, `created_at`; index `(event_type)` |
  | `workflow_schedules` | `id` (`sch` + ULID), `name` (unique), `workflow_type`, `input`, `trigger`, `next_at`, `last_run_id`, `paused` |

- **How the intake works:**
  1. Insert the event with `insert_conflict(:ignore)`; a duplicate returns the stored event.
  2. Select candidate subscriptions by `event_type`, locking each candidate run's open-run row in
     `workflow_id` order, to avoid deadlocks.
  3. Evaluate the matchers in Ruby. For each match, append `EventReceived(subscription_id,
     event)` and enqueue a task.
  - **Cost:** linear in the subscriptions for that event type. That's documented. Very hot event
    types should use correlation keys, and a later version can index the first correlation value.
- **Strategies are evaluated in workflow code.** `wait_for_events` creates one subscription per
  filter and records them as one command. The decision whether `all`, `any` or `until` is
  satisfied is made by replayable workflow code over the `EventReceived` events, so it's
  deterministic. `until` given as an expression is a Ruby block evaluated in the workflow.
- **Quorum waits use the same path.** `count:` with `any:` is satisfied over the recorded
  `EventReceived` events by workflow code, like the other strategies, so it needs no new column in
  `workflow_subscriptions`. Intake deduplication by `(source, event_id)` keeps one delivery from
  counting twice, and a timed-out quorum ends like any other wait.
- **Correlation without an expected value.** The first matched event's extracted value is
  recorded in `CorrelationStarted`. In the same task, the sibling subscriptions' `correlation`
  columns are updated to that value. An event for another value that arrives between the first
  match and that update is matched against the old row. The workflow code then discards it,
  because it re-checks the correlation, and it doesn't consume the wait.
- **Matchers** are registered by name in the provider (`matchers: {"jq" => JqMatcher.new}`). The
  `matcher` column is checked against that map, so a stored name never becomes a constant. A
  subscription whose matcher is missing at boot raises a configuration error.
- **Schedules:**
  - `cron` and `every`: a recurring library job, `mankai.workflows.schedule_tick`, runs every
    10 seconds. It claims due schedules with `FOR UPDATE SKIP LOCKED` (on SQLite, the busy
    handler), starts runs, and advances `next_at` with fugit.
  - `after`: when a run closes, a matching schedule's `next_at` is set to `closed_at + after`, in
    the run's close transaction.
  - `overlap`: defaults to `:skip` and applies to `cron` and `every`, not `after` or `on`. When a
    due schedule's last run is still open, the tick advances `next_at` without starting a run and
    starts no catch-up run later. `overlap: :allow` starts the next run on time. The policy is
    stored in the schedule's `trigger` and synchronised with configuration at boot; an unknown
    value raises a configuration error there. A skipped tick publishes
    `mankai.workflows.schedule.skipped`, registered up front like other workflow notifications.
  - `on`: stored as a start subscription.
- **Retention:** `mankai.workflows.event_cleanup` deletes inbound events older than the
  deduplication window (default 7 days).

## Risks / Trade-offs

- [Matching cost for popular event types] → Correlation keys, a measured benchmark in the docs,
  and a later index on correlation values.
- [Event intake joins the caller's transaction] → Webhook handlers emit in their own transaction.
  The docs show the pattern.
- [Schedules lag by up to 10 seconds] → Documented; the tick interval is configurable.
- [Overlapping time-based runs] → `overlap: :skip` by default for `cron` and `every`, with
  `overlap: :allow` as an explicit opt-in. Skipped ticks never produce catch-up runs.

## Migration Plan

An additive migration via `hanami workflows install --upgrade`. Schedules start once declared and
deployed.
