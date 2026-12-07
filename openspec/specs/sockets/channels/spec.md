# sockets/channels Specification

## Purpose

Defines channels: stateless container components that validate subscription params, choose
streams, and handle client actions, registered explicitly by public name.

## Requirements

### Requirement: Explicit registration
Clients SHALL reach only channels listed in `channels`, which maps public names (1–128 characters
of lowercase letters, digits, `_`, `:` and `-`) to container keys, including slice-qualified keys.
Channels SHALL be resolved again for each request.

#### Scenario: An unlisted channel
- **WHEN** a client subscribes to `admin` and `channels` doesn't list it
- **THEN** the subscription is rejected with `invalid`

### Requirement: Validated params
A channel's `params` block SHALL validate subscription params with dry-schema. A channel without
one SHALL accept only empty params. Invalid params SHALL be rejected with `invalid`.

#### Scenario: A string room
- **WHEN** a channel requires an integer `room` and a client sends `"x"`
- **THEN** the subscription is rejected with `invalid`

### Requirement: Subscribing
`subscribe(subscription)` SHALL return `Success(streams: [...])`, optionally with `data:` for that
subscriber only, or `Failure`. `streams` SHALL be an `Array` of `Stream` objects, or the
subscription SHALL be rejected with `invalid`.

#### Scenario: Accepting with data
- **WHEN** `subscribe` returns `Success(streams: [stream], data: {room: 1})`
- **THEN** the client receives `subscribed` with that data and gets broadcasts on that stream

#### Scenario: A failure or exception
- **WHEN** `subscribe` returns `Failure` or raises
- **THEN** the client receives `rejected` with `unauthorized`

### Requirement: Receiving actions
`receive(subscription, message)` SHALL get the action's `name`, `data` with symbol keys, and
`ref`. `Success(data: {...})` SHALL ack with that data, other `Success` values SHALL ack without
data, `Failure` SHALL send `unauthorized`, and an exception `internal`.

#### Scenario: The default receive
- **WHEN** a channel doesn't define `receive` and a client sends an action with a `ref`
- **THEN** the client receives an `error` with `unauthorized`

#### Scenario: An action for an unknown subscription
- **WHEN** a client sends an action with a subscription id that doesn't exist
- **THEN** it receives an `error` with `invalid`

### Requirement: Unsubscribing
`unsubscribe(subscription)` SHALL run when a subscription ends, including when the connection
closes, and its return value SHALL be ignored.

#### Scenario: A closed tab
- **WHEN** a browser tab with two subscriptions closes
- **THEN** `unsubscribe` runs for both

### Requirement: Subscription attributes
A `Subscription` SHALL expose `id`, `channel`, `params` with symbol keys, `identity` and
`session_id`.

#### Scenario: Reading the user
- **WHEN** a channel reads `subscription.identity.value`
- **THEN** it gets the value the authenticator returned

### Requirement: Oversized subscribed data
When a `subscribed` frame's `data` is larger than `max_payload_size`, the subscription SHALL be
rejected with `internal`.

#### Scenario: Too much initial data
- **WHEN** `subscribe` returns 100 KB of `data`
- **THEN** the client receives `rejected` with `internal`

### Requirement: Channel code on executor threads
The authenticator and channel code SHALL run on `executor_threads` threads, and exceptions SHALL be
published as `mankai.sockets.error`.

#### Scenario: A raising channel
- **WHEN** `receive` raises
- **THEN** `mankai.sockets.error` is published with the exception and session id
