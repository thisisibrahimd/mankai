# Tasks

## 1. Scaffolding

- [ ] 1.1 Create `gems/mankai-workflows` and `gems/mankai-workflows-sql` (gemspecs with `authors = ["Mankai contributors"]`, `required_ruby_version = ">= 3.3"`, `rubygems_mfa_required = "true"`, explicit `files` excluding `spec/`, `~> 0.1.0` core pin, `hanami_diagnostics` metadata on SQL gem, all direct requires declared; `version.rb` 0.1.0; LICENSE; `.rspec`; `.changie.yaml` with `2006-01-02` release date; pinned `.rubocop.yml`; Zeitwerk loaders with manual-require ignores; `spec/integration/loading_spec.rb` in both gems), add them to the root `Gemfile` and `tools/principles/checks/docs_and_repo_checks.rb` (`CORE_PLUGGABLE_GEMS`, `RUBOCOP_PACKAGES`, `EVENT_FILES`) and `tools/principles/rubocop/rules.yml`, and verify `make lint/all` passes
- [ ] 1.2 Add `test/workflows`, `test/workflows-sql`, the matrix entry, `test/all` membership and CI matrix entries for both gems (Ruby 3.3 is already in the shared matrix), and verify `make test/workflows` and `make test/workflows-sql` run their `loading_spec.rb` suites

## 2. Definitions, values and ids

- [ ] 2.1 Implement `Workflow` and `Activity` base classes (using `ClassMethods` / `Dry::Configurable` without `@@` or class ivar state) with settings, `dry-schema` input schema (checking key presence), signal and query declarations, and verify specs for each scenario in `specs/workflows/definitions`
- [ ] 2.2 Implement `Mankai::Workflows::Error < StandardError` + exception subclasses in `errors.rb`, the `Problem` `Data.define` value object in `problem.rb`, the status/close-reason constants, and the id types (`run`, `wf`, `sig`, configurable delimiter with `ConfigurationError` wrapping), and verify unit specs
- [ ] 2.3 Implement `RetryPolicy` directly (backoff kinds `:constant`, `:linear`, `:exponential`, `delay`, `max_delay`, seconds-range jitter, attempt/duration limits, matchers—without coupling to private `Mankai::Jobs::Backoff`), and verify table-driven specs

## 3. Engine on the memory store

- [ ] 3.1 Implement commands, events, the store interface and the thread-safe `Stores::Memory` (mutex-guarded, `.dup` copies, no locks across callbacks), and verify with both RSpec (`store_examples.rb`) and Minitest (`store_contract.rb`) contract suites
- [ ] 3.2 Implement the replayer (Fiber-local execution context + per-task `workflow.dup` isolation for Hanami 3 memoization safety, command matching, non-determinism errors) and verify replay and concurrent-thread specs, including a reordered-activities case
- [ ] 3.3 Implement the executor and dispatcher (lock, load, replay, append, enqueue, status) with the library jobs `mankai.workflows.task` and `mankai.workflows.timer_fired`, and verify specs for `specs/workflows/execution` and `specs/workflows/timers` on the memory backend
- [ ] 3.4 Implement `ActivityTask` (attempt guard, retry, failure recording, transactional option) and `ActivityWatchdog`, and verify specs for each scenario in `specs/workflows/activities`
- [ ] 3.5 Implement signals, `wait_for`, `wait_for_any`, `signal_with_start` and queries, and verify specs for `specs/workflows/signals-and-queries`
- [ ] 3.6 Implement start (id conflict and reuse, joining the caller's transaction), cancel with `shielded`, terminate, execution timeout, history limits and the retention cleanup job, and verify specs for `specs/workflows/lifecycle`

## 4. Determinism guards

- [ ] 4.1 Implement deterministic `now`, `random`, `uuid`, `ulid` and `side_effect`, with the JSON round trip on the first run, and verify specs for `specs/workflows/determinism`
- [ ] 4.2 Implement the Fiber scheduler (set and cleared in `ensure` per replay, `block` and `unblock` support) and the thread-scoped TracePoint guard (disabled in `ensure`) with its allow-list and zero monkey patching, and verify specs on Ruby 3.3, 3.4 and 4.0, including a contended Mutex and a logger call

## 5. Client, notifications, test kit

- [ ] 5.1 Implement the client (`Data.define` records for `describe`/`list`/`history`, bounded `list(limit:)`, input guards) and handles (start, retry, signal, query, cancel, terminate, describe, history, list with run-id cursor), and verify specs for `specs/workflows/client`
- [ ] 5.2 Implement `Instrumenter` (upfront registration, thread-safe `#register`, zero-cost `Instrumenter::NULL`), `Logging` (structured kwargs + `#tagged`, stdlib fallback, zero `Kernel#warn`), and after-commit, replay-aware notifications using `CLOCK_MONOTONIC` durations, and verify specs for `specs/workflows/notifications`
- [ ] 5.3 Implement the test environment (inline run, time skipping, activity stubs, zero `sleep`) and `Testing.replay` with both the RSpec `be_replayable_by` matcher and Minitest assertions, and verify specs for `specs/workflows/testing`

## 6. SQL store & diagnostics

- [ ] 6.1 Write the editable, idempotent migration template and installer (validating `table_prefix` against `/\A[a-z_][a-z0-9_]*\z/` and `migration_dsl` against `%w[ROM::SQL Sequel]`, building `Migration.apply` without `eval`) and verify the generated migration runs on SQLite
- [ ] 6.2 Implement the SQL store on `transaction_database` (Sequel DSL only, zero `Sequel.lit`, locking, conflict-safe inserts, open-run table, retention deletes) and verify the shared store examples on SQLite
- [ ] 6.3 Implement `Mankai::Workflows::SQL::Diagnostics::MissingTables` and `hanami_diagnostics.rb` with unit specs (`spec/unit/mankai/workflows/sql/diagnostics_spec.rb`)
- [ ] 6.4 Add crash tests (raise after events written before job finishes), racing-worker tests, duplicate-activity/late-result tests, pre-fork construction + `Process.fork` regression specs, and `tools/hardening/` coverage (adversarial inputs, stateful store/replay model, lock-free IO, provider late-notifications/retry contract, post-fork & non-UTC TZ matrix), then verify with `make test/hardening` and `make db/up && make test/matrix`

## 7. Hanami integration

- [ ] 7.1 Implement `ProviderSource` (`prepare` upfront event registration without caching a null instrumenter, retry-safe `start` resetting memoized collaborators with 0 threads/DB queries, explicit `library_jobs` read-only check, `in_transaction_mode == :join` & `on_hung_mode == :report` checks, optional `config.store`, slice boundary support, and idempotent `stop` that never closes shared resources) and verify specs for `specs/workflows/hanami-integration`
- [ ] 7.2 Implement the strictly additive `hanami workflows` CLI (`install`, `list`, `show`, `history`, `export`, `cancel`, `terminate`, `retry` with strict JSON `--input`) and verify CLI specs
- [ ] 7.3 Add an onboarding workflow and thin activities (delegating business logic to `Dry::Operation`, `# auto_register: false` base classes) to the demo app, with specs using the test environment, and verify `make test/demo`

## 8. Documentation

- [ ] 8.1 Write the READMEs (1:1 defaults & events parity, standalone Ruby usage, custom store contract, no raw `ENV` in provider snippets), the tutorial "Run your first workflow", guides (`docs/guides/workflows/`: define, activities, signals and queries, determinism and versioning, testing, operations), reference pages, and an explanation page on the engine, then add them to `zensical.toml` and verify `make docs/build`
- [ ] 8.2 Verify YARD `@api`/`@since 0.1.0` across both gems, update AGENTS.md (nine gems, new targets) and the compatibility table, add changelog fragments for both gems, and verify `make lint/all` and `make test/all`

## 9. Integration

- [ ] 9.1 Run an end-to-end check in the demo app with PostgreSQL and `hanami jobs start`: start, signal, a timer across a worker restart, cancel; verify each outcome with `hanami workflows show`

## Workflow follow-up

- Register trusted publishers for `mankai-workflows` and `mankai-workflows-sql` shortly before the first release.
- Release order: `mankai-jobs` (0.3.0), `mankai-jobs-sql` (0.3.0), `mankai-workflows` (0.1.0), `mankai-workflows-sql` (0.1.0).
