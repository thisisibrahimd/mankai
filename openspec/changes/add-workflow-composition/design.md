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
  `async` (bounded by configurable `max_concurrent_futures`, default 100). The engine keeps a ready
  queue ordered by the history position of the event that woke each Fiber. New Fibers are queued in
  creation order. The task ends only when every Fiber is blocked on unrecorded work. *Alternative:*
  threads, which can't be made deterministic.
- **Scopes form a tree.** Each command records its scope id: a deterministic integer path. Cancelling
  a scope records `ScopeCancelled`, then cancels the activity and timer rows in that subtree, all
  in the task commit. `with_timeout` is a scope plus a timer: when `TimerFired` wins, the scope is
  cancelled, and `Mankai::Workflows::TimeoutError < Mankai::Workflows::Error` (mapping to CNCF
  `Problem` type `timeout`, status 408) is raised at the block's entry; scope cancellation raises
  `Mankai::Workflows::CancelledError < Mankai::Workflows::Error`.
- **`retrying` is plain workflow code.** It's a loop with durable `sleep`, and its jitter comes
  from the run's seeded `Random`. No new event types are needed.
- **Child workflows:**
  - `StartChild` creates the child's run rows and enqueues its first task in the parent's commit
    (respecting slice-qualified workflow types and bounded by configurable `max_child_depth`,
    default 16).
  - The child's close transaction appends `ChildCompleted`, `ChildFaulted` or `ChildCancelled` to
    the parent and enqueues a parent task. It locks the parent's open-run row after its own,
    always in child-then-parent order, to avoid deadlocks.
  - Parent-close policies are applied in the parent's close transaction.
- **Updates live in a `workflow_updates` table:**
  - Columns: `update_id`, `run_id`, `name`, `status` (`accepted`, `completed`, `rejected`),
    `reply`, `created_at`.
  - Update names dispatch strictly through declared update handlers (never `public_send` on
    external input) with `dry-schema` key-presence checks (`hash.key?`) and fresh container
    resolution for `Hanami.app.reload`.
  - The validator runs in a read-only replay, like a query, before anything is recorded.
  - Acceptance records `UpdateAccepted` and enqueues a task. The handler runs as a future, and its
    completion writes `reply` in the task commit.
  - The client polls the row with backoff from 50ms up to 500ms using
    `Process.clock_gettime(Process::CLOCK_MONOTONIC)` (with injectable clock/sleeper for sleep-free
    unit tests), bounded by a configurable `max_update_wait` ceiling (default 60s).
- **Heartbeats** update `heartbeat_at` and `heartbeat_details` (size-capped), throttled using
  `Process::CLOCK_MONOTONIC` at most once per `heartbeat_timeout / 2` (default once a second,
  never holding a mutex across DB I/O). Each heartbeat reads `cancel_requested` and raises
  `Mankai::Workflows::CancelledError` when set. The watchdog adds the heartbeat deadline.
- **Async completion tokens** are 32 bytes from `SecureRandom`, base64url, handed out once. Only a
  SHA-256 digest is stored in `token_digest` with a **unique index**, verified with timing-safe
  comparison where compared in Ruby, and invalidated when the activity times out or the run closes.
  `fail_activity(token, problem)` complements `complete_activity(token, result)`.
- **`patched?`** records a `MarkerRecorded(patch: name)` event the first time it returns true. On
  replay, it returns true only if the marker is at that position. `deprecate_patch` accepts the
  marker without requiring it.
- **Continue-as-new** works in one transaction (bounded by configurable `max_continuations` and
  `max_carried_signals` limits):
  - close the old run
  - repoint `workflow_open_runs.run_id`
  - copy unconsumed `SignalReceived` events into the new run's history after `WorkflowStarted`
  - enqueue the first task
- **Local activities** resolve their component fresh from the container (preserving reload and
  slice boundaries) and run in the executor, outside the Fiber, with the guards off, inside the
  task's transaction, enforced via a cooperative monotonic `Mankai::Jobs::TimeLimit` (default ≤10s,
  never `Timeout.timeout`). Their database writes therefore commit with the task. That's documented
  as a feature and a hazard: keep them short because the `workflow_open_runs` `FOR UPDATE` lock is
  held until commit.
- **Suspension** sets `workflow_open_runs.suspended`:
  - Tasks exit early.
  - `ActivityTask` marks a queued attempt `held` and exits.
  - `resume` clears the flag, re-enqueues held attempts, and enqueues a task.
  - Publishes pre-registered `mankai.workflows.workflow.suspended` and
    `mankai.workflows.workflow.resumed` notifications (registered up front in `prepare`).
  - The status the run would have had is derived from its pending work, as in phase 1.
- **Extensibility (principles 3, 13 & 19):**
  - `notify(name, payload)` publishes on a single pre-registered `mankai.workflows.custom`
    notification event (registered up front in `prepare`, carrying `name:` and size-capped `payload:`
    with no secrets) so runtime calls never mutate the event registry dynamically.
  - **The codec** (stateless, thread-safe, duck-typed `#encode`/`#decode`) wraps the store's payload
    columns (including `memo`; `workflow_search` remains plaintext for SQL indexing, documented
    explicitly). Any compressing codec MUST bound `Zlib::Inflate` output size. Codec errors wrap
    their underlying `cause` in `Mankai::Workflows::CodecError < Mankai::Workflows::Error`.
  - **Interceptors** (stateless, thread-safe) use mankai-jobs' middleware shape
    (`call(context) { … }`), with immutable `Data.define` `InterceptorContext`, in three chains:
    client, workflow task and activity attempt.
- **Search attributes** go in a `workflow_search` table with typed columns: `run_id`, `name`,
  `string_value`, `integer_value`, `time_value`, `boolean_value`, with indexes per type. `list(where:)`
  validates every filter key against declared search attributes, checks key presence (`hash.key?`)
  for `false`/`nil`, and uses Sequel's DSL exclusively (zero `Sequel.lit`). *Alternative:* a JSON
  column, but JSON indexing differs on every database.

## Risks / Trade-offs

- [Futures add scheduling complexity] → Property-based specs that replay random interleavings
  against their histories, plus `max_concurrent_futures` cap.
- [Cancellation/timeout exceptions inside Fibers & heartbeats (principle 5 tension)] → Raising
  `CancelledError`/`TimeoutError` (`< Mankai::Workflows::Error`) to unwind scopes and heartbeats is
  an explicit, documented P5 trade-off matching Temporal/CNCF control-flow semantics.
- [Local activities hold the task's `FOR UPDATE` transaction lock (principle 3/6 tension)] →
  Documented explicitly as an opt-in trade-off for atomic writes without queue hops, guarded by a
  cooperative monotonic `TimeLimit` (default ≤10s).
- [Polling for update replies adds latency and load] → Monotonic backoff, short default `wait`, and
  a `max_update_wait` ceiling. A push-based option is a non-breaking later addition.
- [Lock ordering between parent and child] → Always child, then parent. Specs race a parent's
  cancel against a child's completion.

## Migration Plan

An additive, editable, idempotent migration (`hanami workflows install --upgrade` writes it,
validating `table_prefix` against `/\A[a-z_][a-z0-9_]*\z/` and never editing app config files)
adds:
- the `workflow_updates` and `workflow_search` tables
- `suspended` on `workflow_open_runs`
- `memo` on `workflow_runs`
- `token_digest` (unique index), `heartbeat_at`, `heartbeat_details` and `cancel_requested` on
  `workflow_activities`

`mankai-workflows-sql`'s `Hanami::Diagnostics::MissingTables` is updated to diagnose missing
Phase 2 tables/columns and suggest `hanami workflows install --upgrade` + `hanami db migrate`.
Phase 1 histories replay unchanged.
