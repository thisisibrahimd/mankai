# Spec Delta

## Purpose

Publishes what the gem does on the app's dry-monitor notifications bus, so apps can log, measure or forward audit activity without custom hooks, and without exposing event contents.

## ADDED Requirements

### Requirement: Event names and registration
The gem SHALL publish exactly three events, `mankai.audit.record`, `mankai.audit.verify` and `mankai.audit.purge` (as Symbols), and SHALL register all three on the bus during provider `prepare` (when the bus is already available) or when the instrumenter is built, before any event is published.

#### Scenario: Subscribing before the first event
- **WHEN** the provider is prepared or started and the app subscribes to `:"mankai.audit.record"` before recording anything
- **THEN** the subscription succeeds and the first record reaches the subscriber

### Requirement: Record event payload
`mankai.audit.record` SHALL carry `action:` and, after a successful append, `id:`, `chain_key:`, `sequence:`, `actor_type:`, `actor_id:`, `target_type:`, `target_id:` and `tenant_id:`. It SHALL NOT carry `changes`, `metadata`, `ip_address` or `user_agent`.

#### Scenario: Payload of a recorded event
- **WHEN** an event with metadata `{"reason" => "x"}` is recorded
- **THEN** the published payload has the event's `id` and `sequence` and no `metadata` key

### Requirement: Verify and purge payloads
`mankai.audit.verify` SHALL carry `chain_key:` (the argument, or nil), `chains_checked:`, `events_checked:` and `failures:` (an Integer count). `mankai.audit.purge` SHALL carry `before:`, `deleted_count:` and `checkpoints:` (an Integer count).

#### Scenario: Verify payload
- **WHEN** verify finds one failure in two chains
- **THEN** the payload has `chains_checked: 2` and `failures: 1`

### Requirement: Timing and errors
Every published event SHALL have `time:` in milliseconds (measured via monotonic clock). When the instrumented operation raises a `StandardError`, the event SHALL still be published with `exception:` set to that error, and the error SHALL propagate; exceptions raised by a subscriber SHALL NOT trigger a second publish.

#### Scenario: Failed record
- **WHEN** the store raises during append
- **THEN** a `mankai.audit.record` event is published with `exception:` set to the `StoreError`

### Requirement: No bus, no cost
When no notifications bus is configured, `Instrumenter::NULL` SHALL be used and recording SHALL behave the same without allocating instrumentation payloads or publishing anything.

#### Scenario: No notifications component
- **WHEN** the app has no `"notifications"` component and an event is recorded
- **THEN** the event is stored and no error is raised

