# Tasks

## 1. Storage, dependencies & diagnostics

- [ ] 1.1 Declare `fugit` directly in `mankai-workflows.gemspec`, write the additive, editable, idempotent migration (`workflow_inbound_events`, `workflow_subscriptions`, `workflow_schedules` with `slice` columns and slice-qualified unique `name`, validating `table_prefix`, zero `eval`), extend `Hanami::Diagnostics::MissingTables` + unit specs, and verify across `make test/matrix`

## 2. Events

- [ ] 2.1 Implement immutable `Data.define` `CloudEvent` values (`dup.freeze`, `dry-schema` key-presence checks, size/extension bounds) and verify specs for required attributes, malformed/oversized inputs, and generated `evt` ids and times
- [ ] 2.2 Implement the intake (Sequel DSL only, MySQL `on_duplicate_key_update` / `insert_conflict(:ignore)`, candidate fan-out cap, lock ordering, `EventReceived`, enqueue, `mankai.workflows.event.received` / `.emitted` notifications registered in `prepare`) and the workflow `emit` command, and verify specs for `specs/workflows/events`, including a duplicate webhook on the matrix
- [ ] 2.3 Implement the inbound event cleanup job, and verify a spec for the deduplication window

## 3. Subscriptions

- [ ] 3.1 Implement the `path` matcher (`hash.key?` traversal, `#match?` / `#extract` contract), the matcher registry, and filters (exact values and ReDoS-safe regular expressions with Ruby `Regexp` `timeout:` and tagged JSON serialization), and verify table-driven specs
- [ ] 3.2 Implement `wait_for_event` and `wait_for_events` (`one`, `any`, `all`, bounded `until` inside determinism guards, and bounded `count` quorum waits) with correlation, deduplicated counting, and pre-registered `mankai.workflows.correlation.started`/`.completed` notifications; verify specs for `specs/workflows/subscriptions`, including a duplicate event, an invalid count, a timed-out quorum, and a quorum start subscription
- [ ] 3.3 Implement start subscriptions (boot-time workflow/matcher validation, zero DB queries in `start`), and verify a spec that starts a run from an emitted event
- [ ] 3.4 Document events, subscriptions, matcher contract, and webhook pattern in a guide and README, and verify `make docs/build`

## 4. Schedules

- [ ] 4.1 Implement schedule declarations (pure Ruby boot validation, zero DB queries in `start`, slice-qualified names), fork-safe non-destructive upsert on first `schedule_tick` (skipping stale rows with structured warning), `hanami workflows schedules sync [--prune]` / `client.sync_schedules`, `cron`/`every`/`after` triggers, `overlap` policy (`:skip` default, `:allow` opt-in, no catch-up), and pre-registered `mankai.workflows.schedule.triggered`/`.skipped` notifications, and verify specs for `specs/workflows/schedules` (including `HANAMI_SLICES` partial loading) using the test environment's virtual clock
- [ ] 4.2 Implement `on` schedules, plus `pause_schedule`/`resume_schedule` (`Success(Schedule)` / `Failure(:not_found)`) in the client and CLI, extend both RSpec `store_examples.rb` and Minitest `store_contract.rb` + test kit helpers + `tools/hardening/` (CloudEvent/matcher fuzzing, deduplication/quorum stateful model, schedule UTC TZ matrix & fork-safe sync), and verify their specs
- [ ] 4.3 Document schedules and README defaults/events 1:1 parity, verify YARD `@api`/`@since`, add changelog fragments for both gems, and verify `make lint/all`, `make test/hardening`, and `make test/all`

## 5. Integration

- [ ] 5.1 Add a webhook-driven workflow to the demo app (an emitted payment event wakes a waiting order workflow, with thin activities delegating to `Dry::Operation`) and verify it end to end on PostgreSQL and `make test/demo`
