# Spec Delta

## Purpose

Publishes secret-free operational events on the application's dry-monitor notifications bus for logging, metrics, and optional composition with `mankai-audit`.

## ADDED Requirements

### Requirement: Event names and up-front registration
The gem SHALL publish exactly two Symbol events, `:"mankai.history.record"` and `:"mankai.history.prune"`, registering both on the notifications bus during provider `prepare` (when available) or instrumenter initialization before any event is published.

#### Scenario: Subscribing before first write
- **WHEN** the provider is prepared and an app subscribes to `:"mankai.history.record"` before recording
- **THEN** the first `record_create` delivers an event to the subscriber

### Requirement: Secret-free payloads
`mankai.history.record` SHALL publish the outcome-specific keys in design.md "Instrumenter" (written: `skipped: false, conflict: false, id:, version:, actor_type:, actor_id:, transaction_id:`; skipped: `skipped: true, conflict: false`; conflict: `skipped: false, conflict: true`; error: `exception:`) and SHALL NEVER carry `state`, `changes`, `reason`, or `metadata`. `mankai.history.prune` SHALL carry `scope_key`, `all_tenants`, `deleted_count`, and `items_affected`.

#### Scenario: Record payload excludes state and changes
- **WHEN** `record_create` records a Document with `state: {body: "secret"}` and `metadata: {note: "private"}`
- **THEN** the published payload includes `id`, `version`, `skipped: false`, `conflict: false`, and has no `state`, `changes`, or `metadata` keys

#### Scenario: Conflict publishes conflict true without id or version
- **WHEN** `record_update` returns `Failure(:version_conflict)`
- **THEN** `mankai.history.record` is published with `skipped: false`, `conflict: true`, and no `id` or `version` keys

### Requirement: Monotonic timing, error handling, and zero-cost NULL
Every published event SHALL include `time:` in milliseconds measured via `Process::CLOCK_MONOTONIC`. Store error wrapping SHALL run inside the `instrument` block so `exception:` receives the `StoreError`; subscriber exceptions SHALL NOT trigger a second publish. Without a bus, `Instrumenter::NULL` SHALL allocate zero payloads.

#### Scenario: Failed store write publishes StoreError exception
- **WHEN** the store raises during `record_update`
- **THEN** `mankai.history.record` is published with `exception:` set to the `StoreError`
