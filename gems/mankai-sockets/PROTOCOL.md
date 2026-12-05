# mankai-sockets protocol, version 1

This document is the complete wire contract. A client in any language can be written from it alone.

## Transport

The endpoint is mounted at `/sockets` and speaks the WebSocket protocol over a Rack full-hijack
upgrade. Clients must offer the subprotocol `mankai.sockets.v1`; a handshake without it is refused
with HTTP 400. After the upgrade, all frames are UTF-8 JSON objects. Every frame has a string
`type` field. Unknown fields are rejected.

A session runs in this order:

```
client -> server   hello
server -> client   welcome
client -> server   subscribe ...  action ...  unsubscribe ...
server -> client   subscribed / rejected / message / ack / error
either             ping <-> pong
either             close (with a code below)
```

No frame other than `hello` is accepted until `welcome` has been sent. A second `hello` closes the
connection.

## Inbound frames

| type | Fields | Notes |
|---|---|---|
| `hello` | `token` (optional string, at most 2048 bytes) | The token is verified and passed to the app's authenticator. |
| `subscribe` | `id` (string, 1–64 bytes), `channel` (string, 1–128 bytes), `params` (object, default `{}`) | `id` is chosen by the client and unique on this connection. |
| `unsubscribe` | `id` | Stops delivery to that subscription. |
| `action` | `id`, `name` (string, 1–128 bytes), `data` (object, default `{}`), `ref` (optional string, 1–64 bytes) | Calls the channel's action; `ref` asks for a reply. |
| `ping` | — | Answered with `pong`. |
| `pong` | — | Liveness only. |

Examples:

```json
{"type":"hello","token":"eyJ...sig"}
{"type":"subscribe","id":"s1","channel":"chat","params":{"room":42}}
{"type":"action","id":"s1","name":"speak","data":{"body":"hi"},"ref":"r1"}
{"type":"unsubscribe","id":"s1"}
{"type":"ping"}
```

## Outbound frames

| type | Fields | Notes |
|---|---|---|
| `welcome` | `session_id` | Sent once, after a successful `hello`. |
| `subscribed` | `id`, `data` (optional object) | `data` comes from the channel's `subscribe` and is for this subscriber only. |
| `rejected` | `id`, `reason` | `reason` is generic: `invalid`, `unauthorized` or `internal`. The subscription is gone. |
| `message` | `id`, `stream_id`, `data` (object) | One frame per matching subscription. `data` is the broadcast's JSON object. |
| `ack` | `ref`, `data` (optional object) | Only sent when the client supplied `ref`. |
| `error` | `ref`, `reason` | Only sent when the client supplied `ref`; `reason` is generic: `invalid`, `unauthorized` or `internal`. |
| `ping` | — | Answer with `pong`. Also sent by the server as a WebSocket ping for proxies. |
| `pong` | — | Reply to a client `ping`. |

Examples:

```json
{"type":"welcome","session_id":"4f1..."}
{"type":"subscribed","id":"s1","data":{"room":42,"joined_at":"2026-01-01T12:00:00Z"}}
{"type":"message","id":"s1","stream_id":"chat:42","data":{"body":"hi","user_id":7}}
{"type":"ack","ref":"r1"}
{"type":"error","ref":"r1","reason":"unauthorized"}
{"type":"ping"}
```

## Close codes

Reasons are generic on the wire; details go to the app's logs and events.

| Code | Reason | When |
|---|---|---|
| 4400 | `invalid` | Not JSON, unknown type, a bad field, invalid UTF-8, or a frame before `hello`. |
| 4401 | `unauthorized` | Authentication failed, token invalid or expired, or the identity was disconnected. |
| 4408 | `hello timeout` | No `hello` within the configured timeout. |
| 4409 | `duplicate id` | `subscribe` used an `id` already active on this connection. |
| 4410 | `duplicate hello` | A second `hello`. |
| 4429 | `too many subscriptions` | Over the configured limit. |
| 4430 | `too many connections` | The identity has too many connections in this process. |
| 4008 | `slow consumer` | The write buffer is over its limit. |
| 4000 | `idle` | Nothing received for twice the heartbeat interval. |
| 1001 | `going away` | The server is stopping. |

An oversized frame is closed by the WebSocket driver with code 1009.

A client should not reconnect after 4400, 4401, 4429 or 4430: the next attempt would fail the same
way.

## Handshake responses

Before the upgrade, the endpoint answers a plain HTTP request with 426, a disallowed `Origin` with
403, a handshake without the `mankai.sockets.v1` subprotocol with 400, and a server without Rack
full hijack with 501.

## Heartbeats

The server sends a JSON `ping` and a WebSocket ping at the configured interval, and closes idle
connections with 4000. Clients may send `ping` at any time after `welcome`; the server answers
`pong`. Browsers cannot send WebSocket control frames from JavaScript, which is why liveness also
uses JSON frames.

## Streams

A stream is a colon-separated name such as `chat:42`. Clients never choose streams directly:
channels choose them when a subscription is accepted, using parts that cannot contain `:`. Names
starting with `mankai.` are reserved by the gem and cannot be used by apps. Messages are delivered
only to subscriptions whose channel selected that exact stream.
