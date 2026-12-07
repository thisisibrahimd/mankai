# sockets/broadcasting Specification

## Purpose

Defines how server code sends messages to subscribers: validated stream names and the broadcaster,
which works from any process.

## Requirements

### Requirement: Stream names
`Stream.of(*parts)` SHALL join its parts with `:`. Each part SHALL be a non-empty `String`,
`Symbol` or `Integer` without `:`, the name SHALL be at most 255 bytes and SHALL NOT start with
`mankai.`. Otherwise it SHALL raise `ArgumentError`.

#### Scenario: Building a stream
- **WHEN** code calls `Stream.of("chat", 42, "admins")`
- **THEN** the stream's name is `chat:42:admins`

#### Scenario: A reserved name
- **WHEN** code calls `Stream.of("mankai.control")`
- **THEN** it raises `ArgumentError`

### Requirement: Broadcasting
`broadcaster.call(stream, data)` SHALL encode `data` as JSON, publish it through the backend and
return `Success(id)`, or `Failure(:too_large)` above `max_payload_size`. A non-`Stream` or
non-`Hash` argument SHALL raise `ArgumentError`.

#### Scenario: A large broadcast
- **WHEN** a job broadcasts 70 KB of data
- **THEN** it gets `Failure(:too_large)`, and nothing is sent

### Requirement: Delivery to subscriptions
Every subscription whose channel selected the stream SHALL receive `data` in a `message` frame.

#### Scenario: Two subscribers
- **WHEN** two connections subscribed to `chat:1` and a broadcast goes to `chat:1`
- **THEN** both receive a `message` frame

### Requirement: Broadcasting without a server
Publishing SHALL NOT need a running WebSocket server, so jobs and consoles can broadcast.

#### Scenario: From a console
- **WHEN** an operator broadcasts from `hanami console` with the SQL backend
- **THEN** connections in the web processes receive it
