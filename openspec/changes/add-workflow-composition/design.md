# Design

## Context

Builds on the phase 1 engine (`add-mankai-workflows`):
- replay in one Fiber
- commands matched to history by position
- atomic task commits on the jobs database
- activity rows with attempt guards
- the watchdog job
- `workflow_open_runs` as the lock for each workflow

## Goals / Non-Goals

**Goals:**

- Every feature here keeps replay deterministic, and stays atomic within a task commit.
- Each CNCF need from phase 4 is met by a general-purpose Ruby feature: `fork` by futures, task
  `timeout` by `with_timeout`, `try`/`retry` by `retrying`, `run: workflow` by child workflows,
  suspend by suspension.

**Non-Goals:**

- Push delivery of update replies. Callers poll; LISTEN/NOTIFY can come later behind the same
  API.
- Multi-region or cross-database children.

## Decisions

- **Futures are child Fibers driven by the engine.** One root Fiber per run, plus one Fiber per
  `async`. The engine keeps a ready queue ordered by the history position of the event that woke
  each Fiber. New Fibers are queued in creation order. The task ends only when every Fiber is
  blocked on unrecorded work. *Alternative:* threads, which can't be made deterministic.
- **Scopes form a tree.** Each command records its scope id: a deterministic integer path. Cancelling
  a scope records `ScopeCancelled`, then cancels the activity and timer rows in that subtree, all
  in the task commit. `with_timeout` is a scope plus a timer: when `TimerFired` wins, the scope is
  cancelled, and the `timeout` error is raised at the block's entry.
- **`retrying` is plain workflow code.** It's a loop with durable `sleep`, and its jitter comes
  from the run's seeded `Random`. No new event types are needed.
- **Child workflows:**
  - `StartChild` creates the child's run rows and enqueues its first task in the parent's commit.
  - The child's close transaction appends `ChildCompleted`, `ChildFaulted` or `ChildCancelled` to
    the parent and enqueues a parent task. It locks the parent's open-run row after its own,
    always in child-then-parent order, to avoid deadlocks.
  - Parent-close policies are applied in the parent's close transaction.
- **Updates live in a `workflow_updates` table:**
  - Columns: `update_id`, `run_id`, `name`, `status` (`accepted`, `completed`, `rejected`),
    `reply`, `created_at`.
  - The validator runs in a read-only replay, like a query, before anything is recorded.
  - Acceptance records `UpdateAccepted` and enqueues a task. The handler runs as a future, and its
    completion writes `reply` in the task commit.
  - The client polls the row with backoff, from 50ms up to 500ms, until `wait` runs out.
- **Heartbeats** update `heartbeat_at` and `heartbeat_details`, at most once per
  `heartbeat_timeout / 2` (default once a second). Each heartbeat reads the activity row's
  `cancel_requested` flag and raises when it's set. The watchdog adds the heartbeat deadline.
- **Async completion tokens** are 32 bytes from `SecureRandom`, base64url, handed out once. Only a
  SHA-256 digest is stored, in `token_digest`. A ULID isn't used here because it's predictable and
  shows its creation time.
- **`patched?`** records a `MarkerRecorded(patch: name)` event the first time it returns true. On
  replay, it returns true only if the marker is at that position. `deprecate_patch` accepts the
  marker without requiring it.
- **Continue-as-new** works in one transaction:
  - close the old run
  - repoint `workflow_open_runs.run_id`
  - copy unconsumed `SignalReceived` events into the new run's history after `WorkflowStarted`
  - enqueue the first task
- **Local activities** run in the executor, outside the Fiber, with the guards off, inside the
  task's transaction. Their database writes therefore commit with the task. That's documented as
  a feature and a hazard: keep them short.
- **Suspension** sets `workflow_open_runs.suspended`:
  - Tasks exit early.
  - `ActivityTask` marks a queued attempt `held` and exits.
  - `resume` clears the flag, re-enqueues held attempts, and enqueues a task.
  - The status the run would have had is derived from its pending work, as in phase 1.
- **The codec** wraps the store's payload columns at the store boundary. History hashes and replay
  always see decoded values.
- **Interceptors** use mankai-jobs' middleware shape (`call(context) { … }`), in three chains:
  client, workflow task and activity attempt.
- **Search attributes** go in a `workflow_search` table with typed columns: `run_id`, `name`,
  `string_value`, `integer_value`, `time_value`, `boolean_value`, with indexes per type. That works
  on all four databases. *Alternative:* a JSON column, but JSON indexing differs on every database.

## Risks / Trade-offs

- [Futures add scheduling complexity] → Property-based specs that replay random interleavings
  against their histories.
- [Polling for update replies adds latency and load] → Backoff and a short default `wait`. A
  push-based option is a non-breaking later addition.
- [Local activities lengthen transactions] → A default timeout of 10 seconds or less, and docs.
- [Lock ordering between parent and child] → Always child, then parent. Specs race a parent's
  cancel against a child's completion.

## Migration Plan

An additive migration (`hanami workflows install --upgrade` writes it) adds:
- the `workflow_updates` and `workflow_search` tables
- `suspended` on `workflow_open_runs`
- `memo` on `workflow_runs`
- `token_digest`, `heartbeat_at`, `heartbeat_details` and `cancel_requested` on
  `workflow_activities`

Phase 1 histories replay unchanged.
