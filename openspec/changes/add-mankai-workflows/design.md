# Design

## Context

- Workflows run only on mankai-jobs: SQL in production, memory in tests. The change
  `prepare-mankai-jobs-for-workflows` provides `library_jobs`, `transaction_database` and
  prefixed job ids. `add-mankai-id` provides ULIDs and id types.
- In mankai-jobs-sql, transactional jobs commit their writes, the jobs they enqueue and their
  completion together (`store.rb` `finish_within_transaction`). A non-succeeded outcome rolls back.
- The concurrency rule `{limit: 1, key:, on_conflict: :block}` parks jobs in `jobs_blocked`; it
  doesn't drop them.
- When mankai-jobs gives up on a job, it moves it to the failed state and emits a `fail`
  notification outside any transaction. Nothing durable is recorded for a workflow to wait on.
  Runs lost with a crashed or pruned worker first go through the job's retry rules
  (`Runner#recover`).
- The `timeout` setting is cooperative since jobs 0.2.0: `TimeLimit` is passed to jobs as the
  `time_limit:` keyword and checked at `steps` checkpoints. `Runtime::RunMonitor` reports hung runs
  once through `mankai.jobs.hung` and `JobHungError` without interrupting the thread.
- Workers poll their queues in the order configured, then by ascending priority. Since jobs 0.2.0,
  a job becoming ready wakes idle workers on commit: PostgreSQL `NOTIFY`, SQLite `data_version`, or
  the in-process hub. MySQL, MariaDB, `wakeup: :poll` and unsupported PostgreSQL adapters still
  poll every `polling_interval`; `fallback_polling_interval` polling remains the fallback. Wake-ups
  take effect only when the transaction that made the job ready commits, so they fit the atomic
  task commit. The dispatcher still polls every second for due jobs.
- The gemspecs allow Ruby >= 3.3; CI runs 4.0, 3.4 and 3.3.

## Goals / Non-Goals

**Goals:**

- Temporal's programming model in plain Ruby, with no server.
- The core statuses, errors and retry policy line up with the CNCF DSL, so phase 4 needs no
  special cases in the core.
- Every commit is atomic on the jobs database.

**Non-Goals (this phase):**

- futures, child workflows, updates, heartbeats, versioning, continue-as-new, suspend (phase 2)
- events and schedules (phase 3)
- the DSL (phase 4)
- a UI, OpenTelemetry, and a sticky-execution cache (later)

## Decisions

### Engine: history plus replay in a Fiber

Workflow code runs in a non-blocking `Fiber`. Every workflow API call yields a command (a `Data`
value) to the engine. The engine either:
- answers it from the history event at the next position (replay), or
- records it and stops the Fiber once every path is blocked (new work).

*Alternative:* memoising steps by name, as Inngest does. It's simpler, but loses Temporal's
matching by position, which is what detects non-determinism. It also handles loops and branches
poorly.

```
gems/mankai-workflows/lib/mankai/workflows/
  workflow.rb activity.rb client.rb handle.rb registry.rb errors.rb problem.rb retry_policy.rb
  ids.rb logging.rb instrumenter.rb
  engine/ executor.rb replayer.rb context.rb commands.rb events.rb dispatcher.rb
          fiber_scheduler.rb call_guard.rb
  jobs/   workflow_task.rb activity_task.rb activity_watchdog.rb timer_fired.rb cleanup.rb
  store.rb stores/memory.rb provider_source.rb cli.rb testing.rb testing/
gems/mankai-workflows-sql/lib/mankai/workflows/sql/
  store.rb migration.rb diagnostics.rb hanami_diagnostics.rb templates/
```

Zeitwerk ignores `version.rb`, `errors.rb`, `cli.rb`, `testing.rb`, and `testing/` in
`mankai-workflows`, and `version.rb`, `hanami_diagnostics.rb`, and `templates/` in
`mankai-workflows-sql`, as in the other gems. `errors.rb` defines `Mankai::Workflows::Error <
StandardError` and all Ruby exception subclasses (`ConfigurationError`, `IllegalCallError`,
`NonDeterminismError`, `ActivityFailedError`, `UnsupportedError`) per principle 5; `problem.rb`
defines the immutable `Mankai::Workflows::Problem` `Data.define` value object for CNCF error
records. The library job `mankai.workflows.timer_fired` lives in `jobs/timer_fired.rb`, alongside
`mankai.workflows.task` in `jobs/workflow_task.rb`.

### One workflow task & thread-safe replay isolation

The `mankai.workflows.task` job is `transactional: true`, with concurrency
`{limit: 1, key: workflow_id, on_conflict: :block}`. Each task:

1. Locks `workflow_open_runs` for the workflow id with `FOR UPDATE` (via Sequel's query DSL, zero
   `Sequel.lit`). Signals, results, timers and cancels take the same lock.
2. Exits if the run is closed or the task's `run_id` is stale.
3. Loads the history, resolves the workflow component fresh from the container (never cached across
   tasks, preserving `Hanami.app.reload`), and replays it in an isolated per-task instance
   (`workflow.dup` with engine execution context stored in Fiber-local storage, never on shared
   `Workflow` instance variables—Hanami 3 memoizes container components across threads).
4. Appends new events, writes activity and timer rows, enqueues their jobs, updates the run
   status, and finishes the job, all in one commit.
5. On non-determinism, returns a `Failure`. The job's writes roll back, and mankai-jobs retries
   the task with its backoff.

The task is never a unique job. A unique check would drop a task enqueued by a signal that arrives
mid-task.

### Provider lifecycle, library_jobs, and storage contract

- **Five-stage lifecycle (principles 9 & 13):**
  - `prepare` registers all 16 `mankai.workflows.*` events on `notifications` up front (via
    thread-safe `Instrumenter#register`, with zero-cost `Instrumenter::NULL` when absent), without
    caching a null `Instrumenter` if `notifications` is registered between `prepare` and `start`.
  - `start` resets memoized collaborators so retries after a `ConfigurationError` rebuild cleanly,
    validates configuration idempotently (0 threads, 0 DB queries, 0 extra pools), and registers
    `workflows` (the client) plus the library job components.
  - `stop` is idempotent and releases only resources owned by the provider; it never stops or
    disconnects a shared `jobs_backend` or `transaction_database`.
- **Explicit `library_jobs` wiring (principles 1, 3 & 9):** Apps configure
  `config.library_jobs = Mankai::Workflows::LIBRARY_JOBS` in `config/providers/queue.rb`. This keeps
  `Registry::Library` immutable after boot and lets lazy-booted workers (`hanami jobs start`)
  auto-start `:workflows` on demand when claiming `mankai.workflows.*` jobs. `:workflows`'s `start`
  verifies read-only that `queue.registry` maps `Mankai::Workflows::LIBRARY_JOBS` and raises an
  actionable `Mankai::Workflows::ConfigurationError` showing the exact line to add if missing.
- **Same connection, enforced (with custom `config.store` escape hatch per principle 19):**
  By default, `Mankai::Workflows::SQL::Store` is built on `jobs_backend.transaction_database` and
  has no database setting of its own. Unless an explicit custom `config.store` is supplied, the
  provider raises `ConfigurationError` at boot when:
  - the jobs backend is neither SQL nor memory;
  - the SQL backend's `in_transaction_mode` isn't `:join`;
  - the SQL backend's `on_hung_mode` isn't `:report`.
- **Slices (principle 7):** A slice may register its own `:workflows` provider sharing the app's
  `queue.backend` / store (without owning its shutdown on slice `stop`). Slice workflow types and
  activity keys are slice-qualified (e.g. `"billing:activities.charge"`), resolving `Deps[...]`
  strictly from the owning slice container and tolerating partial loading (`HANAMI_SLICES`).
- **Diagnostics (principle 20):** `mankai-workflows-sql` declares
  `spec.metadata["hanami_diagnostics"] = "lib/mankai/workflows/sql/hanami_diagnostics.rb"` and ships
  `Diagnostics::MissingTables` matching missing workflow tables across SQLite/PG/MySQL/MariaDB.

### Activities run their own attempts

`ActivityTask` never lets mankai-jobs fail a job for an activity error, because nothing would tell
the workflow. Instead:
- Each attempt runs a Sequel DSL conditional update on `workflow_activities`
  (`where(run_id: ..., seq: ..., status: "scheduled", attempt: attempt).update(...)`) before calling
  the activity. A stale or duplicate job updates nothing and exits.
- On error, `Mankai::Workflows::RetryPolicy` (implementing `:constant`, `:linear`, and
  `:exponential` backoff with configurable `delay`, `max_delay`, and seconds-range `jitter` directly
  rather than coupling to `@api private` `Mankai::Jobs::Backoff`, validating finite non-negative
  reals and capping extreme exponents) decides:
  - when attempts remain, re-enqueue with `wait:` in the same transaction as `attempt + 1`
  - otherwise, record `ActivityFailed` and enqueue a workflow task
- Errors in the engine itself still raise, and mankai-jobs retries them. The attempt guard makes
  that safe.
- History records only the scheduling and the outcome. Attempts live in the activity row.

### Watchdog for timeouts

One `mankai.workflows.activity_watchdog` job per activity, scheduled with `at:` at the earliest
deadline among schedule-to-start, start-to-close and schedule-to-close. When it runs, it:
- times the activity out (retrying when attempts remain and the timeout allows), or
- reschedules itself at the next deadline.

It never interrupts a thread. The jobs library's own timeout is cooperative too (`time_limit:`),
and its `RunMonitor` only reports hung runs, so neither is a hard limit: the watchdog is the only
mechanism that enforces activity deadlines. An activity class may still set `timeout` as an opt-in
cooperative limit. With `on_hung: :restart`, a worker can record a hung activity job as failed
outside the engine's outcome path; the default `:report` keeps the watchdog authoritative, and the
workflows provider verifies `jobs_backend.on_hung_mode == :report` at boot. *Alternative:* an
interrupting `Timeout.timeout` as the default, which is unsafe for arbitrary code.

### Storage

| Table | Key columns |
|---|---|
| `workflow_runs` | `run_id` PK; `workflow_id`, `type`, `status`, `close_reason`, `queue`, `input`, `result`, `error`, `parent_run_id`, `continued_from_run_id`, `history_length`, `execution_deadline`, `started_at`, `closed_at`, `updated_at`; indexes `(workflow_id, run_id)` and `(type, status, run_id)` |
| `workflow_open_runs` | `workflow_id` PK, `run_id` |
| `workflow_events` | PK `(run_id, seq)`; `type`, `data`, `recorded_at` |
| `workflow_activities` | PK `(run_id, seq)`; `key`, `queue`, `status`, `attempt`, `retry_policy`, `timeouts`, `first_scheduled_at`, `scheduled_at`, `started_at`, `last_error`, `closed_at` |
| `workflow_timers` | PK `(run_id, seq)`; `fire_at`, `status` |

- **JSON columns are `text`,** as in mankai-jobs-sql. All SQL uses Sequel's query DSL with bound
  parameters (zero `Sequel.lit`), and `table_prefix` is validated in valid UTF-8/ASCII against
  `/\A[a-z_][a-z0-9_]*\z/` (`migration_dsl` against `%w[ROM::SQL Sequel]`; zero `eval` in
  `Migration.apply`). All SQL timestamps normalize to UTC (`.getutc`) so non-UTC host timezones
  with `Sequel.database_timezone = nil` never drift.
- **Boundary validation:** JSON payloads reject circular references, excessive nesting depth,
  invalid UTF-8/non-ASCII-compatible encodings, and non-finite floats (while allowing acyclic
  shared DAGs); durations, timeouts, and retry delays reject `NaN`, `±Infinity`, `Complex`, and
  overflow integers (`10**400`).
- **Conflicting inserts don't raise.** They use `insert_conflict(:ignore)`, or
  `on_duplicate_key_update` on MySQL, as `semaphores.rb` does, so a unique violation never
  aborts the caller's transaction on PostgreSQL.
- **`workflow_open_runs` replaces a partial unique index,** which MySQL and MariaDB lack.
- **Memory store thread safety:** `Stores::Memory` guards all mutable state with a `Mutex`, returns
  copies (`.dup`), never exposes raw mutable collections via `attr_reader`, and never invokes
  callbacks or enqueues while holding a lock.
- **Retention:** a `mankai.workflows.cleanup` recurring library job deletes closed runs past
  retention in batches, oldest `run_id` first.

### Ids

| Id | Format |
|---|---|
| run | `run` + lowercase ULID |
| default workflow id | `wf` + lowercase ULID |
| signal | `sig` + lowercase ULID |
| `ulid` helper | lowercase ULID, unprefixed, deterministic (time from `now`, randomness from the run's seeded `Random`) |
| history position, activity and timer ids within a run | integer `seq`. These must be dense and identical on every replay, so ULIDs don't fit. |

The delimiter is one provider setting, `id_delimiter`, defaulting to `_` (validated at boot,
wrapping `Mankai::ID::ConfigurationError` into `Mankai::Workflows::ConfigurationError` with `cause`
preserved). Columns are sized from `IdType#length`, assuming the longest allowed delimiter (8
characters).

### Determinism guards

- **Zero monkey patching (principle 14):** Guards use Ruby's `Fiber.set_scheduler` and `TracePoint`
  only—never core-class reopening or refinements.
- **Fiber scheduler.** `Fiber.set_scheduler` applies to the whole thread, so the replayer sets it
  before resuming the workflow Fiber and clears it in `ensure`.
- **Its hooks:**
  - `io_wait` and `kernel_sleep` raise `IllegalCallError`
  - `block` and `unblock` implement waiting properly, so a contended `Mutex` (from Zeitwerk
    autoloading, for example) works
- **The call guard** is `TracePoint.new(:c_call, :call)` enabled with `target_thread:` while
  workflow code runs, always disabled in `ensure`, with an allow-list of library paths (the engine,
  logger, dry-monitor).
- **The guard is off in production by default,** because of its cost. `guard_calls: true` turns
  it on; outside Hanami (when no `Hanami` constant is loaded), `guard_calls` defaults to `false`
  unless passed explicitly.
- **Elapsed durations** (notifications, watchdogs, internal timers) use
  `Process.clock_gettime(Process::CLOCK_MONOTONIC)`, distinct from the run's deterministic UTC
  `now`.

### Statuses, errors and cancellation

- **Statuses use the CNCF names, plus a `close_reason` column.** `continued_as_new` and
  `timed_out` aren't CNCF statuses, so they're close reasons.
- **Value objects (`Data.define`, principle 4):** `Problem` (`type`, `status`, `title`, `detail`,
  `instance`, `details`), `RunDescription`, `HistoryEvent`, `Page`, `Signal`, `RetryPolicy`, and
  `Timeouts` are immutable `Data.define` values; caller-supplied hashes/arrays are copied via
  `dup.freeze`. Ruby exceptions inherit from `Mankai::Workflows::Error < StandardError`.
- **Cancelling is a status, not an error.** A cancelled run has no error and no HTTP-style status.
  The earlier idea of borrowing 499 is dropped. *Alternative:* a `cancelled` error type with 499,
  which would invent a status code where the CNCF spec has none.

### Retrying a closed run
`retry(workflow_id, **input)` is an explicit client operation, not an automatic policy. When all
runs for an id are closed, it starts a new run with the same workflow id, a new run id and the
given input (or the latest run's recorded input when none is given), in the caller's transaction if
one is open. The given input is validated against the workflow's declared input schema, as with
`start`. `retry` takes no `id_conflict` or `id_reuse` option, and a run whose history was deleted
by retention counts as no run at all. `hanami workflows retry` exposes the same operation, with an
optional `--input` JSON object (parsed strictly with `JSON.parse` and rejecting non-Hash payloads).
Earlier histories stay immutable, and unconsumed signals don't carry over as they do with
`continue_as_new`. An open run returns `Failure[:already_started, run_id]`. Nothing is replayed
from the old run, so retrying is safe only when the workflow's activities are idempotent, as the docs
require for at-least-once execution. The new run publishes the usual `mankai.workflows.workflow.started`
notification; there is no separate retry event.

### Queue and priority

- **Default queue: `mankai-workflows`.** It's namespaced, so it can't collide with an app's own
  `workflows` queue.
- **Default task priority: `-10`.** Workflow tasks are short and unblock activities, so a backlog
  of bulk jobs on a shared queue shouldn't delay them.
- **Docs guidance.** Workers poll queues in the order listed, then by priority, so the guides
  recommend listing `mankai-workflows` first, or giving it its own worker thread pool. Activities
  use `default` unless the call or class names a queue, so a custom worker config must serve
  `default` too; the default `hanami jobs start` config serves every queue.
  *Alternative:* no priority, which leaves the guidance as the only lever.

## Risks / Trade-offs

- [Replay cost grows with history] → History limits (warn at 10k, fault at 50k events).
  Continue-as-new comes in phase 2; a sticky cache only if metrics demand it.
- [Step latency: two queue hops, a commit and a wake-up per hop] → Jobs 0.2.0 wake-ups remove the
  idle-worker polling wait on PostgreSQL, SQLite and in-process, but MySQL, MariaDB and
  `wakeup: :poll` still poll every `polling_interval`, and the dispatcher polls every second for
  due timers. The ~200ms figure comes from the pre-wake-up jobs library; re-measure it on the
  matrix before quoting it. Local activities in phase 2 remove one queue hop.
- [Database write load: about six writes per activity] → Documented with figures from the matrix
  runs.
- [CRuby `Fiber.set_scheduler` & `TracePoint(target_thread:)` vs JRuby (principle 3 tension)] →
  Determinism guards rely on CRuby's Fiber scheduler and thread-targeted TracePoint APIs; on runtimes
  lacking them, guards degrade with a structured warning while core replay remains portable.
  Dedicated specs cover Ruby 3.3, 3.4, and 4.0.
- [Atomic commit enforcement vs custom stores (principle 19 tension)] → Default boot refuses jobs
  backends that cannot join the SQL transaction (`in_transaction: :join`, `on_hung: :report`) to
  guarantee durability; passing an explicit `config.store` opts out for custom adapters implementing
  the documented store contract.
- [Lazy `Workflow` subclass check vs fail-fast boot (principle 9 tension)] → `start` validates the
  `config.workflows` map shape and container key presence without eagerly resolving every workflow
  component (avoiding eager repo/DB boot and circular `Deps["workflows"]` cycles); `is_a?(Workflow)`
  is checked on resolution.
- [Activities run at least once] → Docs explain idempotency, and the transactional activity
  option covers activities that only write to the database. A whole-run `retry` repeats those
  activities, so it needs the same idempotency.
- [Non-determinism after a careless deploy] → Retried tasks, a notification, replay tests in CI,
  `terminate` for operators, and `patched?` in phase 2.

## Migration Plan

New gems. Apps install both gems, run `hanami workflows install` and migrate, then add the
`mankai-workflows` queue to their worker config. Rolling back means removing the provider; the
tables can stay.
