# How workflows work

`mankai-workflows` implements durable execution by combining an append-only event history with
existing `mankai-jobs` workers. This page explains the replay model, transactional commits,
concurrency fencing, and determinism guards.

## Event-sourced replay

When a workflow run wakes up to process a workflow task (`mankai.workflows.task`), the engine does
not serialize Ruby call stacks or heap memory. Instead, it:

1. Locks the open run row for `workflow_id` inside a database transaction (`FOR UPDATE`).
2. Loads the run's append-only history from `workflow_events` in sequence order.
3. Instantiates a fresh `workflow.dup` inside a non-blocking Ruby `Fiber` and replays `#run` from
   the beginning.
4. Satisfies every previously recorded command (`activity`, `sleep`, `wait_for`, `now`,
   `random`, `uuid`, `ulid`, `side_effect`) directly from history without re-running side effects.
5. Suspends the `Fiber` at the first unresolved wait point (or finishes if `#run` returns or
   raises), appends the newly produced events, and enqueues any follow-up `mankai-jobs` jobs in
   the same transaction.

Because the engine copies the workflow instance (`workflow.dup`) per task and isolates execution
state in a Fiber-local context, Hanami's memoized components remain thread-safe even under JRuby
or multi-threaded workers.

## Atomic commits with `mankai-jobs-sql`

With `mankai-workflows-sql`, workflow tables live in `jobs_backend.transaction_database`, and the
provider enforces `in_transaction: :join` and `on_hung: :report` on `mankai-jobs-sql`.

Whenever a workflow task commits new events and schedules activities or timers, both the history
inserts and the job enqueues happen inside one SQL transaction. If the worker crashes or rolls
back before commit, neither the events nor the jobs persist.

## One open run per workflow ID

Instead of relying on partial unique indexes (which MySQL and MariaDB lack), `mankai-workflows-sql`
maintains a `workflow_open_runs` table keyed by `workflow_id`. Starting a run inserts into
`workflow_open_runs` using dialect-native conflict-ignoring SQL (`ON CONFLICT DO NOTHING` on
PostgreSQL/SQLite, `INSERT IGNORE` on MySQL/MariaDB) so conflicts never abort an enclosing
PostgreSQL transaction. When a run closes, its row is deleted from `workflow_open_runs`.

## Activity fencing and retries

Each scheduled activity stores a monotonically increasing `attempt` counter in
`workflow_activities`. When a worker runs `mankai.workflows.activity`, it atomically claims the
exact expected `(run_id, seq, attempt)` tuple. Stale retries or late results from a timed-out
attempt fail the attempt guard and are ignored without corrupting workflow history.

## Determinism guards

Because workflow code replays from the top on every wake-up, non-deterministic I/O or clocks inside
`#run` can diverge from recorded history. During each replay, the engine installs two opt-in/layered
guards in an `ensure` block:

- **Non-blocking `Fiber.scheduler`**: Intercepts blocking I/O, `Kernel#sleep`, process waits, and
  DNS resolution inside the workflow Fiber and raises `Mankai::Workflows::IllegalCallError`, while
  allowing contended `Mutex` synchronization to proceed safely.
- **Thread-scoped `TracePoint` guard** (enabled by default in Hanami `development` and `test`):
  Flags direct calls to `Time.now`, `Random`, `SecureRandom`, `Kernel#rand`, and `Kernel#system`
  from workflow code without monkey-patching Ruby core classes.

## Cooperative multi-Fiber scheduling

When workflow code spawns concurrent branches with `async`, `with_timeout`, or `update` handlers,
the engine runs each branch in a non-blocking `Fiber` driven by a deterministic scheduler. The
scheduler drains its FIFO ready queue before waking the single blocked Fiber (or pending
`UpdateAccepted` event) with the lowest recorded history sequence number (`seq`). Because wake order
is derived strictly from committed history sequence numbers, every replay reproduces the exact same
Fiber interleaving regardless of which external activity finished first.

## Deadlock-free parent and child locking

When a child workflow closes, the engine records the child's outcome into the parent run while
holding the child's `workflow_open_runs` row lock first and acquiring the parent's lock second.
When a parent closes and applies a `parent_close` policy (`:terminate` or `:request_cancel`), those
actions run inside `store.after_commit` after the parent releases its row lock. This single lock
direction prevents AB-BA deadlocks across PostgreSQL, MySQL, MariaDB, and SQLite.

## Payload codecs and indexed search

A configured `config.codec` encodes and decodes payload columns (`input`, `memo`, `result`,
`error`, event data, update payloads, and heartbeat details) before persistence and after loading.
Declared search attributes are stored separately in `workflow_search` as typed, plaintext indexed
columns so `Client#list(where:)` can filter and range-scan runs with standard SQL indexes.

