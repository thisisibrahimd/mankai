# Operations and testing

This page covers the limits that protect the server, how to run sockets in a separate process, and how
to test channels and broadcasts.

## Limits

The provider settings control resource use:

| Setting | Default | Protects | When it's exceeded |
|---|---|---|---|
| `max_frame_size` | `65_536` | A single inbound frame, in bytes | Close code 1009 |
| `max_payload_size` | `60_000` | A broadcast, or `subscribed` data, in bytes of JSON | `Failure(:too_large)`, or a `rejected("internal")` |
| `max_subscriptions` | `100` | Subscriptions per connection | Close code 4429 |
| `max_buffered_bytes` | `1_048_576` | Unsent bytes per connection | Close code 4008 |
| `max_connections_per_identity` | `20` | Connections per identity, per process | Close code 4430 |
| `hello_timeout` | `10` | Seconds before the client must send `hello` | Close code 4408 |
| `heartbeat_interval` | `15` | Seconds between server pings | Close code 4000 after twice this |
| `executor_threads` | `4` | Threads that run the authenticator and channel code | Work queues up |

The server pings every `heartbeat_interval`, sends a WebSocket ping for proxies, and closes
connections it hasn't heard from in twice that interval. Every setting is in the
[Sockets reference](../../sockets/index.md#provider-settings), and every close code is in
[PROTOCOL.md](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-sockets/PROTOCOL.md#close-codes).

The connection limit is per process. Behind a load balancer, each process enforces its own limit.

## HTTP responses

Requests that never become a websocket get a plain HTTP response from the endpoint:

| Status | Cause |
|---|---|
| 426 | A normal request to `/sockets`, without a websocket upgrade |
| 403 | The `Origin` isn't in `allowed_origins` |
| 400 | The client didn't offer the `mankai.sockets.v1` subprotocol |
| 501 | The server doesn't support Rack full hijack; use Puma |

## Run sockets in a separate process

Sockets run in your web process by default. To give them their own process, start a second Puma
with the same `config.ru` and send `/sockets` to it from your proxy. It runs the whole middleware
stack, so session authentication keeps working:

```bash
bundle exec puma config.ru -p 2301
```

If you authenticate with [tokens](authentication.md#tokens) only, the second process can serve the
endpoint alone:

```ruby
# sockets.ru
require "hanami/boot"

run Hanami.app["sockets.endpoint"]
```

```bash
bundle exec puma sockets.ru -p 2301
```

This file skips the app's middleware, so there is no session there. Either way, the web process
and job workers reach the sockets process only through the SQL backend.

## Share broadcasts across processes

The memory backend only reaches connections in its own process. Add `mankai-sockets-sql` when you
run several Puma workers or servers, a separate sockets process, or jobs that broadcast:

```ruby
# Gemfile
gem "mankai-sockets", group: [:default, :cli]
gem "mankai-sockets-sql", group: [:default, :cli]
```

```bash
bundle exec hanami sockets install --backend=sql
bundle exec hanami db migrate
```

```ruby
# config/providers/sockets.rb
require "mankai/sockets"
require "mankai/sockets/sql"

# inside configure:
config.backend = Mankai::Sockets::SQL.backend(gateway: "db.gateway")
```

See [Sockets SQL](../sql/sockets.md) for the table, polling and retention model.

## Test a channel

Channels are components, so build one with its dependencies and call `subscribe` and `receive`
directly. `RecordingBroadcaster` records broadcasts instead of sending them. This spec tests the
chat channel and its `PostMessage` operation from
[Channels and broadcasting](channels.md#call-an-operation-from-receive):

```ruby
# spec/channels/chat_spec.rb
require "mankai/sockets/testing"

RSpec.describe Bookshelf::Channels::Chat do
  include Mankai::Sockets::Testing::Channels
  include Mankai::Sockets::Testing::Matchers

  subject(:channel) { described_class.new(post_message: post_message) }

  let(:broadcaster) { Mankai::Sockets::Testing::RecordingBroadcaster.new }
  let(:post_message) { Bookshelf::Operations::PostMessage.new(broadcaster: broadcaster) }
  let(:subscription) do
    subscription_for(params: {room: 1}, identity: Mankai::Sockets::Identity.new(key: "user:7", value: "7"))
  end

  it "listens to the room's stream" do
    result = channel.subscribe(subscription)

    expect(result.value![:streams]).to eq([Mankai::Sockets::Stream.of("chat", 1)])
  end

  it "broadcasts what was said" do
    result = channel.receive(subscription, message("speak", body: "hi"))

    expect(result).to be_success
    expect(broadcaster).to have_broadcast(
      Mankai::Sockets::Stream.of("chat", 1), a_hash_including(body: "hi", user_id: "7")
    )
  end

  it "fails on an empty message" do
    result = channel.receive(subscription, message("speak", body: " "))

    expect(result).to be_failure
    expect(broadcaster.broadcasts).to be_empty
  end
end
```

The helpers:

- `subscription_for(params:, identity:, id:, channel:)` builds a `Subscription`.
- `message(name, data)` builds a `Message`; `message("speak", body: "hi")` works too.
- `have_broadcast(stream, data = nil)` matches a recorded broadcast to that stream. Pass a Hash for
  an exact match, a matcher such as `a_hash_including` for a partial one, or nothing to match any
  data. A failure lists what was broadcast.
- `assert_broadcast(broadcaster, stream, data = nil)` is the Minitest equivalent. It raises
  `Minitest::Assertion` when Minitest is loaded, and `RuntimeError` otherwise.

Use the `:memory` backend in the test environment, so nothing needs a database table:

```ruby
config.backend = Hanami.env?(:test) ? :memory : Mankai::Sockets::SQL.backend(gateway: "db.gateway")
```

## Test a backend

Backend authors can use the shared examples in `mankai/sockets/testing/backend_examples`. The
backend contract (`publish`, `subscribe`, `unsubscribe`, `start`, `stop`, and the factory's
`Context`) is in the [Sockets reference](../../sockets/index.md#backends).

## Production checklist

- Authenticate every private connection; don't ship `allow_anonymous` for private data.
- Enable sessions, or use tokens, for whatever your authenticator reads.
- Set `allowed_origins` to the exact origins you serve.
- Decide whether sockets run in the web process or a separate one.
- Use the SQL backend when more than one process must broadcast, and size the database pool for
  `executor_threads` plus one.
- Review the limits for your payloads and connection counts.
- Terminate TLS at the proxy and forward the `Upgrade` and `Connection` headers.
- Monitor `mankai.sockets.error`, `reject` and `disconnect` events.

## Next

- [Sockets SQL](../sql/sockets.md): the cross-process backend.
- [Sockets reference](../../sockets/index.md): every limit and setting.
- [PROTOCOL.md](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-sockets/PROTOCOL.md):
  frames and close codes.
