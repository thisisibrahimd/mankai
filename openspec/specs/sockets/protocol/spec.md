# sockets/protocol Specification

## Purpose

Defines version 1 of the mankai-sockets wire protocol: the handshake, the JSON frames each side
sends, the connection flow, generic reasons, close codes and heartbeats.

## Requirements

### Requirement: Subprotocol and frame format
The handshake SHALL require the subprotocol `mankai.sockets.v1`. After the upgrade, every frame
SHALL be a text frame with one UTF-8 JSON object with a string `type`, and only the fields listed
for that type.

#### Scenario: An unknown field
- **WHEN** a client sends `{"type":"ping","extra":1}` after `welcome`
- **THEN** the server closes the connection with code 4400

### Requirement: Hello first
A client's first frame SHALL be `hello`, with an optional `token` of at most 2048 bytes. The server
SHALL reply `welcome` with a `session_id`, or close with 4401 if authentication fails. Any other
first frame SHALL close with 4400, and a second `hello` with 4410.

#### Scenario: Subscribing before hello
- **WHEN** a client's first frame is `subscribe`
- **THEN** the server closes the connection with code 4400

### Requirement: Inbound frames
After `welcome`, the server SHALL accept `subscribe` (`id` 1–64 bytes, `channel` 1–128 bytes,
optional `params`), `unsubscribe` (`id`), `action` (`id`, `name` 1–128 bytes, optional `data` and
`ref` 1–64 bytes), `ping` and `pong`.

#### Scenario: Unsubscribing an unknown id
- **WHEN** a client unsubscribes an id it never subscribed
- **THEN** the server ignores the frame

#### Scenario: A duplicate subscription id
- **WHEN** a client subscribes with an id already active on its connection
- **THEN** the server closes the connection with code 4409

### Requirement: Outbound frames
The server SHALL send `welcome`, `subscribed` (`id`, optional `data`), `rejected` (`id`, `reason`),
`message` (`id`, `stream_id`, `data`), `ack` (`ref`, optional `data`), `error` (`ref`, `reason`),
`ping` and `pong`. `ack` and `error` SHALL be sent only for actions with a `ref`.

#### Scenario: An action without ref
- **WHEN** a client sends an action without `ref` that fails
- **THEN** the server sends no `error` frame

### Requirement: Generic reasons
The `reason` of `rejected` and `error` frames SHALL be `invalid`, `unauthorized` or `internal`, and
SHALL never carry details from the app.

#### Scenario: A detailed failure
- **WHEN** a channel returns `Failure(:account_suspended)`
- **THEN** the client receives `unauthorized`

### Requirement: Close codes
The server SHALL close with 1001 (stopping), 1009 (frame too large), 4000 (idle), 4008 (slow
consumer), 4400 (invalid), 4401 (unauthorized), 4408 (hello timeout), 4409 (duplicate id), 4410
(duplicate hello), 4429 (too many subscriptions) or 4430 (too many connections), with a generic
reason string.

#### Scenario: Stopping the server
- **WHEN** the server shuts down with open connections
- **THEN** each closes with code 1001

### Requirement: Handshake responses
Before upgrading, the endpoint SHALL answer, checked in this order: 426 for a non-WebSocket
request, 403 for a missing or disallowed `Origin`, 400 without the subprotocol, and 501 when the
web server lacks Rack full hijack.

#### Scenario: A plain GET
- **WHEN** a browser requests the endpoint with a normal GET
- **THEN** the response is 426

### Requirement: Heartbeats
Every `heartbeat_interval`, the server SHALL send a JSON `ping` and a WebSocket ping control frame,
and close a connection that sent nothing for twice the interval with 4000. It SHALL answer a client
`ping` with `pong`.

#### Scenario: A silent client
- **WHEN** a client sends nothing for 31 seconds with `heartbeat_interval` of 15
- **THEN** the server closes it with code 4000

### Requirement: Streams chosen by the server
Clients SHALL never choose streams. A broadcast SHALL be delivered only to subscriptions whose
channel selected that exact stream, with its name in `stream_id`.

#### Scenario: Two rooms
- **WHEN** a client's subscription selected `chat:1` and a broadcast goes to `chat:2`
- **THEN** the client receives nothing
