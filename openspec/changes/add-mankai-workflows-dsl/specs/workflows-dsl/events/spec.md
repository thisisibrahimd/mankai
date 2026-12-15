# Spec Delta

## Purpose

Maps the DSL's `listen`, `emit` and `schedule` features onto the core event intake, subscriptions
and schedules.

## ADDED Requirements

### Requirement: listen
`listen.to` SHALL support `one`, `any` (including an empty list, which matches every event), `all`
and `until`, with filters and correlation evaluated by a jq matcher. Its output SHALL be the
consumed events in order.

#### Scenario: Correlated listening
- **WHEN** a task listens for `all` of two event types, correlated by `${ .data.orderId }`
- **THEN** it completes only when both events carry the same order id

### Requirement: Reading events
`listen.read` SHALL select `data` (the default), `envelope` (the whole CloudEvent) or `raw`
(the undecoded data).

#### Scenario: Reading the envelope
- **WHEN** a listen task sets `read: envelope`
- **THEN** each output event includes `id`, `source`, `type` and `data`

### Requirement: Processing events one at a time
`listen.foreach` SHALL run its tasks for each consumed event, in order, finishing one before the
next. Its `output.as` SHALL transform each event's result.

#### Scenario: Counting items
- **WHEN** a listen task with `foreach` consumes three `item.added` events
- **THEN** its tasks run three times, in arrival order

### Requirement: emit
`emit` SHALL deliver its event through the core intake when the task commits. The runtime SHALL
fill in `id` and `source` when they're omitted, and keep any given explicitly.

#### Scenario: Emitting without an id
- **WHEN** a task emits an event with only `type` and `data`
- **THEN** the delivered event has a generated `evt` id and the document's source

### Requirement: schedule
A document's `schedule` SHALL register a core schedule: `every`, `cron`, `after`, or `on` with
`read`. Runs started by `on` SHALL receive the consumed events as an array in `$workflow.input`.

#### Scenario: Starting on an event
- **WHEN** a document schedules `on: {one: {with: {type: com.shop.order.placed}}}`, and that event
  is emitted
- **THEN** a run starts, and `$workflow.input[0]` is the event's data
