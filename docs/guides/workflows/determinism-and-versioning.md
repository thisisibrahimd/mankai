# Keep workflows deterministic

Because the engine replays `#run` from the beginning every time a workflow resumes, workflow code
must produce the same sequence of commands given the same event history.

## Use deterministic workflow helpers

Replace non-deterministic Ruby calls inside `#run` with the helpers on `Mankai::Workflows::Workflow`:

| Avoid inside `#run` | Use instead |
|---|---|
| `Time.now` | `now` |
| `Kernel#sleep` | `sleep(seconds)` |
| `rand` / `Random.new` | `random` (returns a seeded deterministic `Random`) |
| `SecureRandom.uuid` | `uuid` |
| `Mankai::ID::ULID.generate` | `ulid` |
| Quick read-only lookup / config snapshot | `side_effect { ... }` (JSON-round-tripped and recorded) |
| Database writes, HTTP requests, mailers | `activity("activities.name", ...)` or `activity!("activities.name", ...)` |

## How the determinism guards help

During every replay, the engine runs `#run` under a non-blocking `Fiber.scheduler` that raises
`Mankai::Workflows::IllegalCallError` on blocking I/O, `Kernel#sleep`, process waits, and DNS
lookups, while allowing contended `Mutex` locks (such as stdlib `Logger`) to proceed.

In Hanami `development` and `test` environments (`config.guard_calls` defaults to `true`), a
thread-scoped `TracePoint` guard also catches direct calls to `Time.now`, `Random`, `SecureRandom`,
`Kernel#rand`, and `Kernel#system`.

## Safely evolve running workflows

When changing a workflow class that has open runs in production:

1. Never reorder, delete, or change the activity/timer/signal type of commands that existing runs
   have already recorded.
2. Export representative histories from production with `hanami workflows export WORKFLOW_ID` and
   check them against your updated class in CI using `be_replayable_by` or `Testing.replay`.
3. For breaking structural changes, register a new workflow type (for example `"onboarding_v2"`)
   in `config.workflows` and let existing runs drain on the old type.
