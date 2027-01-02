# Spec Delta

## Purpose

Takes CloudEvents into the workflow engine, from outside or from workflows themselves, stores them
once, and routes them to subscribed runs.

## ADDED Requirements

### Requirement: CloudEvent values
Events SHALL be immutable `Data.define` CloudEvents 1.0 values (`data` and `extensions` copied via
`dup.freeze`) with `id`, `source`, `type`, `time` (normalized to UTC `.getutc`), `subject`,
`datacontenttype`, `dataschema`, `data`, and extension attributes.

#### Scenario: Building a valid CloudEvent
- **WHEN** a caller emits a Hash with valid `source`, `type`, and `data`
- **THEN** the engine builds a frozen `CloudEvent` value with UTC `time`

### Requirement: CloudEvent validation & size bounds
`type` and `source` SHALL be required and validated with `dry-schema` key-presence checks
(`hash.key?`). Non-Hash/non-CloudEvent inputs, invalid UTF-8/NUL bytes, oversized payloads
(`max_event_bytes`), or excess extensions SHALL return `Failure[:invalid_event, errors]` without
raising `NoMethodError`.

#### Scenario: An event missing its type or malformed
- **WHEN** a caller emits an event without `type`, passes a non-Hash, or exceeds `max_event_bytes`
- **THEN** `emit` returns `Failure[:invalid_event, errors]`

### Requirement: Durable intake & notifications
`emit(event)` SHALL store the event (bounded by a configurable per-event candidate fan-out cap)
and, in the same transaction, record `EventReceived` in every run whose subscription it matches and
enqueue their workflow tasks. After commit, the engine SHALL publish pre-registered
`mankai.workflows.event.received` (and `mankai.workflows.event.emitted` for workflow-emitted
events) carrying `id`, `source`, `type`, and matched count—never raw `data` secrets.

#### Scenario: Delivering to a waiting run
- **WHEN** a run waits for `com.shop.order.paid` with `data.order_id` 7, and that event is emitted
- **THEN** the run's history gets `EventReceived` with the full event, and the run continues
- **AND** `mankai.workflows.event.received` is published after commit

### Requirement: Deduplication by source and id
Emitting an event whose `source` and `id` match an event stored within the retention period SHALL
deliver nothing, and return `Success` with the original event.

#### Scenario: A webhook delivered twice
- **WHEN** a payment provider retries a webhook, and the app emits the same event twice
- **THEN** waiting runs receive the event once

### Requirement: Generated ids
An emitted event without an `id` SHALL get a lowercase ULID prefixed `evt`, and an event without
`time` SHALL get the intake time.

#### Scenario: An event without an id
- **WHEN** a caller emits an event without `id`
- **THEN** the stored event's id matches `evt_` followed by a lowercase ULID

### Requirement: Emitting from workflows
`emit(event)` in workflow code SHALL deliver the event through the intake when the task commits.
The event's id SHALL default to a deterministic ULID, and its source to the workflow type.

#### Scenario: A workflow notifying another
- **WHEN** workflow A emits `com.shop.invoice.ready`, and workflow B waits for it
- **THEN** B receives the event after A's task commits, and A's replays emit nothing again

### Requirement: Events are not buffered for future subscriptions
An event SHALL be delivered only to subscriptions that exist when it is emitted.

#### Scenario: An event before anyone listens
- **WHEN** an event is emitted, and a run subscribes to its type one minute later
- **THEN** that run doesn't receive the earlier event
