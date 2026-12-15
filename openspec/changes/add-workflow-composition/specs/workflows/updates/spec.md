# Spec Delta

## Purpose

Lets callers send a running workflow a validated request and wait for the workflow's reply, which
is recorded durably like a signal.

## ADDED Requirements

### Requirement: Declared update handlers
A workflow SHALL declare each update with a data schema, an optional validator, and a handler that
returns the reply. The handler MAY use every workflow API.

#### Scenario: An update rejected by its validator
- **WHEN** an `add_item` update's validator rejects a quantity of 0
- **THEN** the caller receives `Failure[:rejected, reason]`
- **AND** nothing is recorded in history

### Requirement: Durable acceptance and reply
An accepted update SHALL be recorded with a lowercase ULID update id prefixed `upd`. Its reply
SHALL be stored when the handler finishes, and the caller SHALL be able to fetch it later by id.

#### Scenario: A caller that stops waiting
- **WHEN** a caller's wait for the reply times out, and the handler finishes later
- **THEN** fetching the update by id returns its stored reply

### Requirement: Waiting for the reply
`update(workflow_id, name, data:, wait:)` SHALL wait up to `wait` seconds for the reply, and return
`Success(reply)` or `Failure[:pending, update_id]`.

#### Scenario: A quick reply
- **WHEN** a caller sends `add_item` with `wait: 10`, and the handler finishes within 2 seconds
- **THEN** the caller receives `Success` with the reply

### Requirement: Idempotent updates
An update sent with a caller-chosen update id SHALL be processed at most once per run. Repeating it
SHALL return the first update's outcome.

#### Scenario: A retried request
- **WHEN** a caller sends the same update id twice
- **THEN** the handler runs once, and both calls return the same reply
