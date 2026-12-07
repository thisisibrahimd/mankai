# sockets/browser-client Specification

## Purpose

Defines the dependency-free ES module client: consumers, subscriptions, actions, and reconnection
behaviour.

## Requirements

### Requirement: Creating a consumer
`createConsumer(url, options)` SHALL accept a path (using `wss:` on `https:` pages, `ws:`
otherwise), a `ws://` or `wss://` URL, or a function returning one, called before each attempt. Any
other URL SHALL be logged and nothing SHALL connect.

#### Scenario: An http URL
- **WHEN** a page calls `createConsumer("http://example.com/sockets")`
- **THEN** the client logs an error and never connects

### Requirement: Consumer options
The consumer SHALL accept `token` (a string, or a function returning one or a promise of one,
called before each attempt), `reconnect` (`{minDelay: 500, maxDelay: 30000}` ms) and `logger`
(logging is off without one).

#### Scenario: A fresh token each attempt
- **WHEN** `token` is a function and the connection drops
- **THEN** the client calls it again before reconnecting

### Requirement: Explicit connect and close
Nothing SHALL connect before `connect()`. `close()` SHALL close for good, after which `connect()`
does nothing.

#### Scenario: Connecting after close
- **WHEN** a page calls `close()` and then `connect()`
- **THEN** no connection opens

### Requirement: Subscriptions and callbacks
`subscriptions.create({channel, params}, callbacks)` SHALL send the subscription when connected and
after each reconnect, calling `connected(data)`, `received(data)`, `rejected(reason)` (the
subscription is gone) and `disconnected()`.

#### Scenario: A reconnect
- **WHEN** the connection drops and reconnects
- **THEN** each accepted subscription is sent again, and `connected` runs again

### Requirement: Performing actions
`perform(name, data)` SHALL send an action with a `ref` and return a promise that resolves with the
ack's data or rejects with the generic reason, or `not connected` before the connection is
accepted. Pending promises SHALL reject when the connection drops.

#### Scenario: Performing too early
- **WHEN** a page calls `perform` right after `connect()`
- **THEN** the promise rejects with `not connected`

### Requirement: Reconnection
After a drop, the client SHALL reconnect after a full-jitter delay that grows with each failure and
resets after success, re-sending subscriptions except rejected and unsubscribed ones. It SHALL NOT
reconnect after 4400, 4401, 4429 or 4430.

#### Scenario: Disconnected by the app
- **WHEN** the server closes the connection with 4401
- **THEN** the client doesn't reconnect

### Requirement: Heartbeats
The client SHALL reply to server `ping` frames with `pong`.

#### Scenario: A server ping
- **WHEN** the server sends `{"type":"ping"}`
- **THEN** the client sends `{"type":"pong"}`
