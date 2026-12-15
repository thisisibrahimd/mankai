# Tasks

## 1. Storage

- [ ] 1.1 Write the additive migration (`workflow_inbound_events`, `workflow_subscriptions`, `workflow_schedules`) and verify it applies across `make test/matrix`

## 2. Events

- [ ] 2.1 Implement CloudEvent values and validation, and verify specs for required attributes and generated `evt` ids and times
- [ ] 2.2 Implement the intake (deduplication, candidate lookup, lock ordering, `EventReceived`, enqueue) and the workflow `emit` command, and verify specs for `specs/workflows/events`, including a duplicate webhook on the matrix
- [ ] 2.3 Implement the inbound event cleanup job, and verify a spec for the deduplication window

## 3. Subscriptions

- [ ] 3.1 Implement the `path` matcher, the matcher registry and filters (exact values and regular expressions), and verify table-driven specs
- [ ] 3.2 Implement `wait_for_event` and `wait_for_events` (`one`, `any`, `all`, `until` and `count` quorum waits) with correlation, deduplicated counting and its notifications; require a positive `count:` used only with `any:`, and verify specs for `specs/workflows/subscriptions`, including a duplicate event, an invalid count, a timed-out quorum and a quorum start subscription
- [ ] 3.3 Implement start subscriptions, and verify a spec that starts a run from an emitted event
- [ ] 3.4 Document events and subscriptions in a guide (webhook pattern included), and verify `make docs/build`

## 4. Schedules

- [ ] 4.1 Implement the schedule declarations, boot synchronisation, the tick job, the cron, `every` and `after` triggers, and the `overlap` policy for cron and every (`:skip` default, `:allow` opt-in, boot-time validation, no catch-up, skipped-tick notification), and verify specs for `specs/workflows/schedules` using the test environment's virtual clock
- [ ] 4.2 Implement `on` schedules, plus pause and resume in the client and CLI, and verify their specs
- [ ] 4.3 Document schedules, add changelog fragments for both gems, and verify `make all`

## 5. Integration

- [ ] 5.1 Add a webhook-driven workflow to the demo app (an emitted payment event wakes a waiting order workflow) and verify it end to end on PostgreSQL
