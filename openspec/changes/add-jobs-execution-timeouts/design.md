# Design

## Context

- `Runner::Execution#with_timeout` wraps the job body in `Timeout.timeout(seconds, JobTimeoutError)`.
  `Timeout` runs a helper thread that calls `Thread#raise` on the job's thread, so the error can land
  anywhere: between a `BEGIN` and a `COMMIT`, inside a connection pool checkout, or in an `ensure`
  block that was releasing a lock.
- `Steps` already has a cooperative stop: `checkpoint!` throws `Steps::INTERRUPT` when the worker is
  stopping, and the runner turns that into a retry that doesn't use an attempt.
- Reserved keywords live in `EnvelopeBuilder::RESERVED_ARGUMENTS` (`envelope`, `steps`), and
  `Runner.accepts?` decides which keywords to pass.
- SQL workers run jobs on `Runtime::ThreadPool`, as the async backend does. They send process
  heartbeats from a `Runtime::Timer`. The claimed table records only the claiming process and time.
- Since #15, `Store#rescue_claims` records lost jobs through `Runner#recover`, so their retry rules
  apply. `Store#finish` re-checks the claim, so a run whose claim was taken away can't finish twice.
- Since #27, only the supervisor forks, and its timers hold the fork lock while using the database.

## Goals / Non-Goals

**Goals:**

- Never interrupt a job's thread from outside.
- Give jobs a deadline they can check and pass on to the libraries they call.
- Tell operators about runs that are stuck, with enough detail (a backtrace) to find out why.
- Let SQL apps recover stuck jobs automatically, through the same retry rules as crashed jobs.

**Non-Goals:**

- A hard time limit that stops a job mid-operation.
- Detecting hung jobs from another process, for example a dispatcher that reads claim times. That
  would need a deadline column and couldn't capture a backtrace.
- A default `timeout` for every job. `hung_after` covers jobs without one, but only reports them.

## Decisions

### A cooperative deadline instead of `Timeout`

`Execution` builds a `Mankai::Jobs::Deadline` when the run starts, from the job's `timeout` and the
monotonic clock. It has `expires_at` (monotonic seconds, or `nil`), `remaining` (seconds, never below
0, or `nil`), `expired?` and `check!`, which raises `JobTimeoutError` with the current message ("…
ran longer than its 30s timeout"). The runner passes it as `deadline:` when `call` declares it.
`with_timeout` and the `require "timeout"` go away.

*Alternative:* keep `Timeout.timeout` and add the deadline next to it. Rejected: it keeps the unsafe
path as the default for every app that sets `timeout`, against principle 17 (secure defaults).
*Alternative:* an opt-in `interrupt: true`. Rejected for now: `on_hung: :restart` gives SQL apps a
safe hard stop, and an opt-in can be added later without breaking anything.

### Why threads are never killed

`Thread#raise` and `Thread#kill` both stop a thread at an arbitrary point. In a job this can:
- leave a database connection mid-transaction and return it to the pool, so the next job inherits
  the open transaction
- skip or cut short `ensure` blocks, leaving mutexes and advisory locks held
- corrupt state in C extensions that aren't async-safe

A process exit has none of these problems: the database rolls back open transactions and releases
the process's locks when the connections close. So the only hard stop is `on_hung: :restart`, which
stops the whole worker process.

### Checkpoints check the deadline

`Steps.new` gets the deadline next to `interrupted:`. `checkpoint!` first checks `interrupted` (a
stopping worker pauses the job without using an attempt), then calls `deadline.check!`. Progress is
already recorded by the time `checkpoint!` runs, so a retry resumes from the last cursor.

### Late results count

A run that ignores its deadline and returns a result keeps that result. The work happened, and
failing it would make a retry repeat it. This matches River, where a job that returns no error after
its context was cancelled still succeeds.

### One run monitor for both thread-based backends

`Mankai::Jobs::Runtime::RunMonitor` keeps a thread-safe map of running runs: thread, envelope,
start time and deadline. The runner registers a run in `call` and removes it in an `ensure`, so the
monitor always knows exactly what is running. A `Runtime::Timer` (every 10 s, or `hung_grace / 2` if
that is shorter, and at least 1 s) checks the map. A run past its threshold is reported once,
identified by its envelope id and start time:

- `mankai.jobs.hung` with `envelope:`, `running_for:`, `deadline:` and `backtrace:`
- the error reporter with a `JobHungError` whose backtrace is set from `thread.backtrace`

`Thread#backtrace` only reads the thread's stack; it doesn't interrupt it. The async backend and
`Processes::Worker` each own a monitor. The inline and memory backends run jobs on the caller's
thread and don't get one.

### `on_hung: :restart` on SQL workers

When the worker's monitor finds a hung run and `on_hung` is `:restart`, the worker:
1. records the hung jobs through `Store#rescue_claims_of` with a `JobHungError`, so their retry rules
   apply and the claims are gone
2. stops as on TERM: other running jobs get `shutdown_timeout` and go back to ready if they don't
   finish

When the hung run returns later, `Store#finish` finds no claim and ignores the result. After
`shutdown_timeout`, the process exits even though the hung thread is still running; the supervisor
then starts a new worker. In async mode (`hanami jobs start --mode=async`) there is no supervisor
inside the process, so the process exits and the process manager restarts it.

`JobHungError` subclasses `JobTimeoutError`, so one `retry_on JobTimeoutError` covers both a job that
checked its deadline and one that was recorded as hung. It isn't a `WorkerLostError`: the worker
wasn't lost, it chose to give up on the run.

### Options

| Option | Where | Default |
|---|---|---|
| `hung_after` | async backend, SQL backend | 3600 |
| `hung_grace` | async backend, SQL backend | 60 |
| `on_hung` | SQL backend | `:report` |

These are backend options, not worker options, so this change doesn't touch the "Worker options"
requirement that `add-jobs-wakeup-notifications` also modifies.

## Risks / Trade-offs

- [Jobs that relied on `timeout` interrupting blocking calls now run past it] → Breaking-change
  changelog entry and upgrade notes: use library timeouts with `deadline.remaining`, and
  `on_hung: :restart` as the hard stop.
- [`deadline` becomes reserved, so jobs with an argument of that name fail to enqueue] → Listed as
  breaking. Enqueue returns `Failure[:invalid_args, ...]` with the name, so the problem is visible.
- [`on_hung: :restart` drops progress of healthy jobs in the same process] → They get
  `shutdown_timeout` first, and resumable jobs pause at a checkpoint. That's the same cost as a deploy.
- [A transactional job that hangs holds its transaction open until the process exits] → The exit
  closes the connection, which rolls back. Documented next to `transactional`.
- [A monitor bug that reports too much] → Reports are once per run, and reporting never changes a
  job's state unless `on_hung` is `:restart`.

## Migration Plan

- Release mankai-jobs as a breaking minor, then mankai-jobs-sql with its constraint raised.
- No schema change. Rolling back means deploying the previous versions.

## Open Questions

- Keyword name: `deadline:` reads well, but it's a common argument name. `time_limit:` is an
  alternative.
- Should `hung_after` default to `nil` (off) instead of 3600, to keep reports strictly opt-in?
- How finding 7 lands (whether rule-matched retries count toward `max_attempts`) changes how many
  hung recoveries a job gets, but doesn't change this design.
