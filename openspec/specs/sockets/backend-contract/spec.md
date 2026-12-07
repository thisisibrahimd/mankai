# sockets/backend-contract Specification

## Purpose

Defines the contract for socket backends, which carry broadcasts and control messages to listening
connections, and the built-in memory backend.

## Requirements

### Requirement: Backend methods
A backend SHALL implement `publish(stream_name, payload)` returning an `Integer` message id and
working before `start`, `subscribe(stream_name, listener)`, `unsubscribe(stream_name, listener)`,
`start` and `stop`.

#### Scenario: Publishing before start
- **WHEN** a job publishes before any connection started the backend
- **THEN** `publish` returns a message id

### Requirement: Listeners
Listeners SHALL be called with a `Broadcast` (`stream`, `id`, `payload`) on the backend's thread,
and SHALL return quickly without blocking.

#### Scenario: A delivered broadcast
- **WHEN** a message is published on a stream with a listener
- **THEN** the listener receives a `Broadcast` with that stream and payload

### Requirement: Factories
`backend` SHALL accept a backend object or a factory with `call(context)`, where `context` is a
`Mankai::Sockets::Context` with `container`, `instrumenter`, `logger`, `clock` and
`executor_threads`.

#### Scenario: A SQL backend factory
- **WHEN** `backend` is `Mankai::Sockets::SQL.backend`
- **THEN** the provider calls it with a context

### Requirement: Memory backend
The memory backend SHALL deliver each broadcast synchronously inside `publish`, on the caller's
thread, to listeners in the same process only.

#### Scenario: Two Puma workers
- **WHEN** a request in one worker broadcasts on the memory backend
- **THEN** connections in the other worker don't receive it

### Requirement: Shared backend examples
`mankai/sockets/testing/backend_examples` SHALL define `"a mankai-sockets backend"`, checking a
backend against this contract.

#### Scenario: Checking a custom backend
- **WHEN** a spec runs `it_behaves_like "a mankai-sockets backend"`
- **THEN** the backend is checked against every method
