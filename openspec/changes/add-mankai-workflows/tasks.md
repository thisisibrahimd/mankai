# Tasks

## 1. Scaffolding

- [ ] 1.1 Create `gems/mankai-workflows` and `gems/mankai-workflows-sql` (gemspecs, `version.rb` 0.1.0, LICENSE, `.rspec`, changie state, pinned `.rubocop.yml`, Zeitwerk loaders with the manual-require ignores), add them to the root `Gemfile`, and verify `make lint/all` passes
- [ ] 1.2 Add `test/workflows`, `test/workflows-sql`, the matrix entry, `test/all` membership and CI matrix entries for both gems (Ruby 3.3 is already in the shared matrix), and verify `make test/workflows` and `make test/workflows-sql` run empty suites

## 2. Definitions, values and ids

- [ ] 2.1 Implement `Workflow` and `Activity` base classes with settings, input schema, signal and query declarations, and verify specs for each scenario in `specs/workflows/definitions`
- [ ] 2.2 Implement the `Error` value, the status and close-reason constants, and the id types (`run`, `wf`, `sig`, configurable delimiter), and verify unit specs
- [ ] 2.3 Implement `RetryPolicy` (backoff kinds, jitter range, attempt and duration limits, matchers) on top of mankai-jobs `Backoff`, and verify table-driven specs

## 3. Engine on the memory store

- [ ] 3.1 Implement commands, events, the store interface and the memory store, and verify with the first shared store examples (`lib/mankai/workflows/testing/store_examples.rb`)
- [ ] 3.2 Implement the replayer (Fiber, command matching, non-determinism errors) and verify replay specs, including a reordered-activities case
- [ ] 3.3 Implement the executor and dispatcher (lock, load, replay, append, enqueue, status) with the library jobs `mankai.workflows.task` and `mankai.workflows.timer_fired`, and verify specs for `specs/workflows/execution` and `specs/workflows/timers` on the memory backend
- [ ] 3.4 Implement `ActivityTask` (attempt guard, retry, failure recording, transactional option) and `ActivityWatchdog`, and verify specs for each scenario in `specs/workflows/activities`
- [ ] 3.5 Implement signals, `wait_for`, `wait_for_any`, `signal_with_start` and queries, and verify specs for `specs/workflows/signals-and-queries`
- [ ] 3.6 Implement start (id conflict and reuse, joining the caller's transaction), cancel with `shielded`, terminate, execution timeout, history limits and the retention cleanup job, and verify specs for `specs/workflows/lifecycle`

## 4. Determinism guards

- [ ] 4.1 Implement deterministic `now`, `random`, `uuid`, `ulid` and `side_effect`, with the JSON round trip on the first run, and verify specs for `specs/workflows/determinism`
- [ ] 4.2 Implement the Fiber scheduler (set and cleared per replay, `block` and `unblock` support) and the thread-scoped TracePoint guard with its allow-list, and verify specs on Ruby 3.3, 3.4 and 4.0, including a contended Mutex and a logger call

## 5. Client, notifications, test kit

- [ ] 5.1 Implement the client and handles (start, retry, signal, query, cancel, terminate, describe, history, list with run-id cursor), and verify specs for `specs/workflows/client`
- [ ] 5.2 Implement after-commit, replay-aware notifications, and verify specs for `specs/workflows/notifications`
- [ ] 5.3 Implement the test environment (inline run, time skipping, activity stubs) and `Testing.replay` with the `be_replayable_by` matcher, and verify specs for `specs/workflows/testing`

## 6. SQL store

- [ ] 6.1 Write the migration template and installer (prefix, id column sizes) and verify the generated migration runs on SQLite
- [ ] 6.2 Implement the SQL store on `transaction_database` (locking, conflict-safe inserts, open-run table, retention deletes) and verify the shared store examples on SQLite
- [ ] 6.3 Add crash tests (raise after the events are written but before the job finishes), racing-worker tests, duplicate-activity and late-result tests, and verify with `make db/up && make test/matrix`

## 7. Hanami integration

- [ ] 7.1 Implement the provider source (client registration, `library_jobs` wiring, backend and `in_transaction` boot checks, default queue `mankai-workflows`, priority `-10`) and verify specs for `specs/workflows/hanami-integration`
- [ ] 7.2 Implement the `hanami workflows` CLI (`install`, `list`, `show`, `history`, `export`, `cancel`, `terminate`, `retry` with `--input`) and verify CLI specs
- [ ] 7.3 Add an onboarding workflow and activities to the demo app, with specs using the test environment, and verify `make test/demo`

## 8. Documentation

- [ ] 8.1 Write the READMEs, the tutorial "Run your first workflow", guides (`docs/guides/workflows/`: define, activities, signals and queries, determinism and versioning, testing, operations), reference pages, and an explanation page on the engine, then add them to `zensical.toml` and verify `make docs/build`
- [ ] 8.2 Update AGENTS.md (nine gems, new targets) and the compatibility table, add changelog fragments for both gems, and verify `make all`

## 9. Integration

- [ ] 9.1 Run an end-to-end check in the demo app with PostgreSQL and `hanami jobs start`: start, signal, a timer across a worker restart, cancel; verify each outcome with `hanami workflows show`

## Workflow follow-up

- Register trusted publishers for `mankai-workflows` and `mankai-workflows-sql` shortly before the first release.
- Release order: `mankai-id`, `mankai-jobs`, `mankai-jobs-sql`, `mankai-workflows`, `mankai-workflows-sql`.
