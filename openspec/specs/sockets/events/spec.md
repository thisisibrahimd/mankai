# sockets/events Specification

## Purpose

Publishes connection, subscription, action, broadcast and error events without leaking tokens,
params or message data.

## Requirements

### Requirement: Socket events
The server SHALL publish `mankai.sockets.` events `connect` (`session_id`, `identity_key`),
`disconnect` (plus `code`), `subscribe` (`session_id`, `channel`, `subscription_id`),
`unsubscribe`, `reject`, `action` (plus `action`, `outcome`), `broadcast` (`stream`, `bytes`) and
`error` (`exception`, optional `session_id`).

#### Scenario: A failed action
- **WHEN** a channel's `receive` returns `Failure`
- **THEN** `mankai.sockets.action` is published with `outcome: :failure`

### Requirement: No sensitive data
Event payloads SHALL carry ids, names and byte counts, and SHALL NOT carry tokens, params or
message data.

#### Scenario: A broadcast event
- **WHEN** a broadcast is published
- **THEN** its event has the stream and byte count, but not the data

### Requirement: Registration when the provider starts
The events SHALL be registered when the provider starts, on the bus at `notifications_key`.

#### Scenario: Subscribing in after(:start)
- **WHEN** an app subscribes to `mankai.sockets.error` in the provider's `after(:start)`
- **THEN** the subscription succeeds
