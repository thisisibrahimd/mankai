# Tasks

## 1. Storage & diagnostics

- [x] 1.1 Write the additive, editable, idempotent migration template (validating `table_prefix` against `/\A[a-z_][a-z0-9_]*\z/`, adding unique index on `token_digest`, zero `eval`) and `install --upgrade`, extend `Hanami::Diagnostics::MissingTables` + unit specs for Phase 2 tables/columns, and verify it applies on top of the phase 1 schema across `make test/matrix`

## 2. Concurrency and scopes

- [x] 2.1 Implement the multi-Fiber scheduler (`max_concurrent_futures` cap), `async`, `wait_all` and `wait_any`, and verify specs for `specs/workflows/concurrency`, plus property-based replay of random interleavings
- [x] 2.2 Implement cancellation scopes (`CancelledError`, `TimeoutError < Mankai::Workflows::Error`), `with_timeout` and `retrying`, and verify specs for `specs/workflows/cancellation-scopes`
- [x] 2.3 Document concurrency and scopes in a new guide page and verify `make docs/build`

## 3. Children and updates

- [x] 3.1 Implement child workflows (`max_child_depth`, slice-qualified keys, start, await, parent-close policies, lock ordering), and verify specs for `specs/workflows/child-workflows`, including a race between the parent's cancel and the child's completion on the matrix
- [x] 3.2 Implement updates (allowlisted handlers, `dry-schema` key-presence checks, fresh container resolution, validator, acceptance, reply, monotonic client polling with `max_update_wait` and injectable clock/sleeper, idempotent ids with conflict checks), and verify specs for `specs/workflows/updates`
- [x] 3.3 Document children and updates and verify `make docs/build`

## 4. Long-running activities

- [x] 4.1 Implement monotonic throttled heartbeats (`CancelledError`, no locks held across DB I/O), heartbeat timeout in the watchdog, and cancellation through heartbeats, and verify specs for those scenarios in `specs/workflows/heartbeats`
- [x] 4.2 Implement async completion (`complete_activity` & `fail_activity`) with digest-only unique-indexed tokens, timing-safe comparison, timeout/close invalidation, and malformed-token guards, and verify specs
- [x] 4.3 Implement local activities (fresh container resolution, cooperative monotonic `TimeLimit` ≤10s, lock-duration docs), and verify specs for `specs/workflows/local-activities`

## 5. Evolving and long-lived workflows

- [x] 5.1 Implement `patched?` and `deprecate_patch`, and verify specs for `specs/workflows/versioning` with replay fixtures from before and after the patch
- [x] 5.2 Implement continue-as-new (`max_continuations` and `max_carried_signals` caps), signal carry-over and the suggestion flag, and verify specs for `specs/workflows/continue-as-new`
- [x] 5.3 Implement the `Saga` helper, and verify specs for `specs/workflows/sagas`
- [x] 5.4 Implement suspend and resume (held activities, CLI commands, upfront-registered `mankai.workflows.workflow.suspended`/`.resumed` notifications), and verify specs for `specs/workflows/suspension`
- [x] 5.5 Document versioning, continue-as-new, sagas and suspension, and verify `make docs/build`

## 6. Extensibility, search, and contracts

- [x] 6.1 Implement `notify` (via pre-registered `mankai.workflows.custom` event), thread-safe payload codec (`CodecError`, bounded inflate guidance, `Hanami::Settings` key docs), and the three interceptor chains (`Data.define` `InterceptorContext`), and verify specs for `specs/workflows/extensibility`
- [x] 6.2 Implement memo and declared search attributes with `list(where:)` (Sequel DSL only, zero `Sequel.lit`, key-presence checks, UTC timestamp normalization for `workflow_updates.created_at`/`heartbeat_at`/`time_value`, declared-key validation), extend both RSpec `store_examples.rb` and Minitest `store_contract.rb` + test kit helpers + `tools/hardening/` (async token & search filter fuzzing, heartbeat lock-free IO, futures interleaving) for Phase 2, and verify specs on the matrix
- [x] 6.3 Document the codec, interceptors, search, and README event/defaults parity, verify YARD `@api`/`@since`, add changelog fragments for both gems, and verify `make lint/all`, `make test/hardening`, and `make test/all`

## 7. Integration

- [x] 7.1 Extend the demo app with a workflow that fans out to two thin activities (delegating to `Dry::Operation`), waits for an update, and starts a child; verify it end to end on PostgreSQL with a worker restart in the middle and `make test/demo`
