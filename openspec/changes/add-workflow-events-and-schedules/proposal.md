# Proposal

## Why

Signals reach one workflow by id. Many processes instead wait for something that happens somewhere:
- "the order with this id was paid"
- "both the invoice and the shipment events for this customer arrived"

Others start on events or on a schedule. The CNCF DSL requires all of these (`listen`, `emit`,
`correlate`, `schedule`), and they are equally useful in Ruby workflows.

## What Changes

- **CloudEvents intake:** `workflows.emit(event)` stores an event, deduplicated by `source` and
  `id`, and delivers it to matching subscriptions. Events missing an id get a lowercase ULID
  prefixed `evt`.
- **An `emit` command** in workflow code, delivered through the same intake when its task commits.
- **Subscriptions:**
  - `wait_for_event` and `wait_for_events`, with the strategies `one`, `any`, `all` and `until`
  - filters on attributes and data, with exact values or regular expressions
  - correlation keys, where the first matched value sets the expectation when none is given
  - pluggable matchers
- **Start subscriptions:** start a workflow when matching events arrive.
- **Schedules:**
  - `cron`, `every` and `after`, plus `on` (start subscriptions)
  - declared in config, with pause and resume
- **Notifications:** correlation started and completed, event received and emitted, schedule
  triggered.

## Capabilities

### New Capabilities

- `workflows/events`: CloudEvent values, the intake, deduplication, and the `emit` command.
- `workflows/subscriptions`: waiting for events with filters, strategies and correlation; start
  subscriptions; matchers.
- `workflows/schedules`: starting workflows on cron, interval, after-completion and event
  schedules.

### Modified Capabilities

None.

## Impact

- `mankai-workflows`:
  - the engine: subscription commands, `EventReceived`, `Correlation*` events
  - the client: `emit`, schedule management
  - the provider: the `schedules` and `matchers` settings
  - the CLI: `schedules`
- `mankai-workflows-sql`: an additive migration for `workflow_subscriptions`,
  `workflow_inbound_events` and `workflow_schedules`.
- Library jobs: `mankai.workflows.schedule_tick` (recurring) and
  `mankai.workflows.event_cleanup`.
- Depends on `add-workflow-composition` (futures, for `wait_for_events` and `listen` with `until`).
