# How sockets work

A websocket is a long-lived connection between the browser and the server. Either side can send a
message at any time, so the server can push a change without waiting for the browser to ask. This page
explains the pieces and the connection lifecycle.

## The pieces

```text
browser ──connect──► sockets.endpoint ──► channel
                                           │
                                      subscription
                                           │
server ──broadcaster──► stream ────────────┘──► every subscribed browser
```

| Piece | What it is |
|---|---|
| Endpoint | A Rack app mounted in `config/routes.rb` |
| Channel | A component that accepts subscriptions and handles client actions |
| Subscription | One connection's membership in a channel, with validated params |
| Stream | A named destination such as `Stream.of("chat", 42)` |
| Identity | Who the connection belongs to, returned by the authenticator |
| Broadcast | A JSON message sent to every subscriber of a stream |

The endpoint runs in the app's middleware stack, so sessions, logging and security middleware apply
to the upgrade request.

## Setup

Add the gem to the `:cli` group too, so the `hanami sockets` commands load:

```ruby
# Gemfile
gem "mankai-sockets", group: [:default, :cli]
```

```bash
bundle install
bundle exec hanami sockets install --backend=memory
```

The installer copies the browser client into the app (`public/js`, or `app/assets/js` with
hanami-assets) and prints the snippets below. It defaults to `--backend=sql`; see
[Sockets SQL](../sql/sockets.md) for that setup.

Add a base class for channels, like `app/action.rb` is for actions:

```ruby
# app/channel.rb
# auto_register: false
require "mankai/sockets"

module Bookshelf
  class Channel < Mankai::Sockets::Channel
  end
end
```

Register the provider:

```ruby
# config/providers/sockets.rb
require "mankai/sockets"

Hanami.app.register_provider(:sockets, namespace: true, from: :mankai_sockets, source: :sockets) do
  configure do |config|
    config.backend = :memory
    config.allow_anonymous = true # development only; add an authenticator for real users
    config.allowed_origins = :same_origin
    config.channels = {"chat" => "channels.chat"}
  end
end
```

Three settings are required, and the provider raises `Mankai::Sockets::ConfigurationError` at boot
without them:

- `allowed_origins`: which pages may connect.
- `channels`: every channel a browser may use, mapped to its container key. A channel that isn't
  listed can't be reached, and every listed key must exist (`"channels.chat"` is
  `app/channels/chat.rb`).
- `authenticator`, unless `allow_anonymous` is `true`. See
  [Authentication and the browser](authentication.md).

Mount the endpoint:

```ruby
# config/routes.rb
mount Hanami.app["sockets.endpoint"], at: "/sockets"
```

Then [load the browser client](authentication.md#load-the-browser-client) on a page.

The provider registers `sockets.endpoint`, `sockets.broadcaster`, `sockets.server`,
`sockets.backend` and `sockets.channels`, plus `sockets.tokens` when `token_secret` is set. Every
setting and its default is in the [Sockets reference](../../sockets/index.md#provider-settings).

## Connection lifecycle

```text
open ──► hello ──► authenticate ──► subscribe ──► messages ──► close
           │            │               │
           │            └─ reject       └─ rejected
           └─ hello timeout
```

1. The browser opens the connection to the endpoint.
2. The client sends `hello` with its token, if it has one.
3. The authenticator returns an `Identity` or rejects the connection.
4. The client subscribes to channels; `subscribe` decides which streams it listens to.
5. The client sends actions with `perform`; the server sends broadcasts to the subscribed streams.
6. Heartbeats keep the connection alive. The client reconnects with backoff and re-sends its
   subscriptions, except the ones that were rejected. It doesn't reconnect after an authentication
   failure (4401) or a limit it would hit again.

The frame names and close codes are in
[PROTOCOL.md](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-sockets/PROTOCOL.md).

## Backends

| Backend | Reaches | Use it for |
|---|---|---|
| `:memory` | Connections in the same process | Development, tests, single-process apps |
| `Mankai::Sockets::SQL.backend` | Every process that uses the database | Multiple Puma workers or servers |

The memory backend is enough for one Puma process. Add `mankai-sockets-sql` before you run more than
one worker, serve sockets from a separate process, or broadcast from jobs that run in a worker. See
[Sockets SQL](../sql/sockets.md).

## When to use websockets

Use them when the server must push updates with low latency:

- Chat and presence.
- Notifications.
- Live dashboards and counters.
- Collaborative editing.

Don't use them when a periodic request is enough, or when the update can wait for the next page load.
Websockets add a long-lived connection, authentication, origin checks and a process model to operate.

## Next

- [Channels and broadcasting](channels.md): the channel API and audience design.
- [Authentication and the browser](authentication.md): identities, tokens, origins and the client.
- [Operations and testing](operations.md): limits, separate processes and tests.
