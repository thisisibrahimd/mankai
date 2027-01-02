# workflows/updates Specification

## Purpose

Lets callers send a running workflow a validated request and wait for the workflow's reply, which
is recorded durably like a signal.

## Requirements

### Requirement: Declared update handlers
A workflow SHALL declare each update explicitly with a `dry-schema` data schema (checking key
presence via `hash.key?`), an optional validator, and a handler that returns the reply. Incoming
update names SHALL dispatch strictly against declared handlers (never `public_send` on external
input), resolving the workflow fresh from the container. The handler MAY use every workflow API.

#### Scenario: An update rejected by its validator
- **WHEN** an `add_item` update's validator rejects a quantity of 0
- **THEN** the caller receives `Failure[:rejected, reason]`
- **AND** nothing is recorded in history

#### Scenario: Expected update failure outcomes
- **WHEN** a caller sends an undeclared update name, invalid schema data, an update to a missing or
  closed workflow, or an update whose handler faults
- **THEN** `update` returns `Failure(:unknown_update)`, `Failure[:invalid_input, errors]`,
  `Failure(:not_found)`, `Failure(:closed)`, or `Failure[:faulted, problem]` respectively

### Requirement: Durable acceptance and reply
An accepted update SHALL be recorded with a lowercase ULID update id prefixed `upd`. Its reply
(size-capped JSON) SHALL be stored when the handler finishes, and the caller SHALL be able to fetch
it later by id.

#### Scenario: A caller that stops waiting
- **WHEN** a caller's wait for the reply times out, and the handler finishes later
- **THEN** fetching the update by id returns its stored reply

### Requirement: Waiting for the reply
`update(workflow_id, name, data:, wait:)` SHALL poll using `Process::CLOCK_MONOTONIC` (with
injectable clock/sleeper for sleep-free unit tests) up to `wait` seconds—capped by configurable
`max_update_wait` (default 60s)—and return `Success(reply)` or `Failure[:pending, update_id]`.

#### Scenario: A quick reply
- **WHEN** a caller sends `add_item` with `wait: 10`, and the handler finishes within 2 seconds
- **THEN** the caller receives `Success` with the reply

### Requirement: Idempotent updates
An update sent with a caller-chosen update id SHALL be processed at most once per run. Repeating it
with the same name and data SHALL return the first update's outcome; repeating the same `update_id`
with a different name or data SHALL return `Failure[:update_id_conflict, update_id]`.

#### Scenario: A retried request
- **WHEN** a caller sends the same update id twice
- **THEN** the handler runs once, and both calls return the same reply
