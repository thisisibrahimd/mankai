# mankai-sockets protocol, version 1

This page is the complete wire contract between a mankai-sockets server and its clients. Use it to
write a client in any language, or to debug the browser client that ships with the gem. For the
Ruby API, see the [mankai-sockets reference](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-sockets/README.md).

The key words MUST, MUST NOT, SHOULD, SHOULD NOT, and MAY on this page are to be interpreted as
described in [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

## Transport

The server is a Rack endpoint that the app mounts at a path it chooses in its routes. The Mankai
docs use `/sockets`, but a client MUST NOT assume that path; get it from the app. The endpoint
speaks the WebSocket protocol ([RFC 6455](https://www.rfc-editor.org/rfc/rfc6455)) after a Rack
full-hijack upgrade, in which the server takes over the raw TCP socket from the web server.

The following rules apply to the handshake and to every frame:

- In the handshake, the client MUST offer the subprotocol `mankai.sockets.v1`. The server refuses a
  handshake without it with HTTP 400. For every handshake response, see
  [Handshake responses](#handshake-responses).
- After the upgrade, every frame MUST be a text frame that contains one UTF-8 JSON object.
- Every frame has a string `type` field.
- A frame MUST NOT contain fields other than the ones listed for its type. The server treats an
  unknown field as an invalid frame.

## Connection flow

The following outline shows the order of frames on one connection:

```text
client -> server   hello
server -> client   welcome
client -> server   subscribe, action, unsubscribe (any order, any number)
server -> client   subscribed, rejected, message, ack, error
either             ping, answered with pong
either             close, with a code from the close code table
```

A connection goes through these phases:

1. The client opens the WebSocket connection. Its first frame MUST be `hello`. Any other first
   frame closes the connection with code 4400.
2. The server authenticates the connection and replies with `welcome`. If authentication fails,
   the server closes the connection with code 4401 instead.
3. After `welcome`, the client sends `subscribe`, `action`, and `unsubscribe` frames in any order.
   A client SHOULD wait for `welcome` before it sends them.
4. The server replies to subscriptions and actions, and sends a `message` frame for each broadcast
   that matches a subscription.
5. Either side closes the connection. The server uses one of the codes in
   [Close codes](#close-codes).

A second `hello` on the same connection closes it with code 4410.

## Inbound frames

The client can send the following frames:

| Type | Fields | Notes |
|---|---|---|
| `hello` | `token` (optional string, at most 2048 bytes) | The server verifies the token and passes its subject to the app's authenticator. |
| `subscribe` | `id` (string, 1–64 bytes), `channel` (string, 1–128 bytes), `params` (optional object, default `{}`) | The client chooses `id`. It MUST be unique among the active subscriptions on this connection. |
| `unsubscribe` | `id` | Stops delivery to that subscription. The server ignores an unknown `id`. |
| `action` | `id`, `name` (string, 1–128 bytes), `data` (optional object, default `{}`), `ref` (optional string, 1–64 bytes) | Calls the channel's action handler for subscription `id`. A `ref` asks the server to reply with `ack` or `error`. |
| `ping` | None | The server replies with `pong`. |
| `pong` | None | Signals that the client is alive. The server doesn't reply. |

The following lines show one example of each inbound frame type, except `pong`:

```json
{"type":"hello","token":"eyJ...sig"}
{"type":"subscribe","id":"s1","channel":"chat","params":{"room":42}}
{"type":"action","id":"s1","name":"speak","data":{"body":"hi"},"ref":"r1"}
{"type":"unsubscribe","id":"s1"}
{"type":"ping"}
```

## Outbound frames

The server sends the following frames:

| Type | Fields | Notes |
|---|---|---|
| `welcome` | `session_id` | Sent once, after a successful `hello`. |
| `subscribed` | `id`, `data` (optional object) | The channel accepted the subscription. `data` comes from the channel and goes only to this subscriber. |
| `rejected` | `id`, `reason` | The channel refused the subscription, which no longer exists. `reason` is one of the [generic reasons](#generic-reasons). |
| `message` | `id`, `stream_id`, `data` (object) | A broadcast on stream `stream_id` for subscription `id`. The server sends one frame for each matching subscription. |
| `ack` | `ref`, `data` (optional object) | The action succeeded. Sent only when the action had a `ref`. |
| `error` | `ref`, `reason` | The action failed. Sent only when the action had a `ref`. `reason` is one of the [generic reasons](#generic-reasons). |
| `ping` | None | The client SHOULD reply with `pong`. |
| `pong` | None | The reply to a client `ping`. |

The following lines show one example of each outbound frame type, except `pong`:

```json
{"type":"welcome","session_id":"4f1..."}
{"type":"subscribed","id":"s1","data":{"room":42,"joined_at":"2026-01-01T12:00:00Z"}}
{"type":"rejected","id":"s2","reason":"invalid"}
{"type":"message","id":"s1","stream_id":"chat:42","data":{"body":"hi","user_id":7}}
{"type":"ack","ref":"r1"}
{"type":"error","ref":"r1","reason":"unauthorized"}
{"type":"ping"}
```

### Generic reasons

The `reason` field of `rejected` and `error` frames never carries details from the app. It's one
of the following values:

- `invalid`: the server couldn't accept the request as sent, for example because it names an
  unknown channel or subscription, or its params fail validation.
- `unauthorized`: the app's channel refused the request. A subscription that fails with an
  exception is also reported as `unauthorized`.
- `internal`: the server failed while it handled an action or built a subscription reply.

For the server-side situation behind each reason, see
[Failure reasons sent to the client](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-sockets/README.md#failure-reasons-sent-to-the-client).

## Close codes

The server closes a connection with one of the following codes. The reason string is generic; the
details go to the app's logs and events.

| Code | Reason | When |
|---|---|---|
| 1001 | `going away` | The server is stopping. |
| 1009 | Set by the WebSocket driver | An inbound frame is larger than the server's maximum frame size. |
| 4000 | `idle` | The server received nothing for twice the heartbeat interval. |
| 4008 | `slow consumer` | The connection's unsent data is over the server's buffer limit. |
| 4400 | `invalid` | A frame isn't valid JSON or UTF-8, has an unknown type or a bad field, or arrives before `hello`. |
| 4401 | `unauthorized` | Authentication failed, the token is invalid or expired, or the app disconnected the identity. |
| 4408 | `hello timeout` | The client didn't send `hello` within the configured timeout. |
| 4409 | `duplicate id` | A `subscribe` frame used an `id` that's already active on this connection. |
| 4410 | `duplicate hello` | The client sent a second `hello`. |
| 4429 | `too many subscriptions` | A `subscribe` frame went over the subscription limit for one connection. |
| 4430 | `too many connections` | The identity already has the maximum number of connections in this server process. |

After close code 4400, 4401, 4429, or 4430, a client SHOULD NOT reconnect automatically, because
the next attempt fails in the same way. After any other code, a client MAY reconnect. It SHOULD
wait a random, increasing delay between attempts.

## Handshake responses

Before the upgrade, the endpoint can answer with one of the following HTTP responses. The server
checks the conditions in the order listed:

| Status | Cause |
|---|---|
| 426 Upgrade Required | The request isn't a WebSocket upgrade request. |
| 403 Forbidden | The `Origin` header is missing or isn't allowed by the app. |
| 400 Bad Request | The client didn't offer the `mankai.sockets.v1` subprotocol. |
| 501 Not Implemented | The web server doesn't support Rack full hijack. |

## Heartbeats

At the configured heartbeat interval, the server sends a JSON `ping` frame and a WebSocket ping
control frame. It closes a connection that sent nothing for twice that interval with code 4000.

The protocol uses JSON `ping` and `pong` frames in addition to WebSocket control frames, because
browser JavaScript can't send WebSocket control frames. A client MAY send `ping` at any time after
`welcome`; the server replies with `pong`.

## Streams

A stream is a named destination for broadcasts, such as `chat:42`. The name is made of parts
joined with colons, and no part contains a colon. Stream names that start with `mankai.` are
reserved for the server.

Clients never choose streams. The app's channel chooses them when it accepts a subscription. The
server delivers a broadcast only to subscriptions whose channel selected that exact stream name,
and reports the name in the `stream_id` field of the `message` frame.
