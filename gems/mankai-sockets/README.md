<img src="../../assets/logo/mankai-logo.svg" alt="Mankai" width="72">

# mankai-sockets

Websockets for Hanami apps: an endpoint you mount in routes, channels that are container
components, a validated frame protocol, and a dependency-free browser client.

The wire contract is in [PROTOCOL.md](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-sockets/PROTOCOL.md).

## Setup

```ruby
# Gemfile: the :cli group adds the `hanami sockets ...` commands
gem "mankai-sockets", group: [:default, :cli]
# Optional: broadcasts between processes (see "Backends")
gem "mankai-sockets-sql", group: [:default, :cli]
```

```bash
bundle install
bundle exec hanami sockets install                  # --backend=sql is the default
bundle exec hanami sockets install --backend=memory # no migration
```

The installer copies the browser client into the app and prints the provider, route and session
snippets below. With hanami-assets in the bundle it copies the client to
`app/assets/js/mankai-sockets.js`; without it, to `public/js/mankai-sockets.js`. With
`--backend=sql` it also writes the `create_mankai_sockets_messages` migration, but only when
`mankai-sockets-sql` is in the `:cli` group: `hanami` loads only that group, and without the gem it
prints a reminder and writes nothing.

Add a base class for your channels, like `app/action.rb` is for actions. It requires the gem, so
channel classes load in specs and the console before the provider starts:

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
    config.authenticator = lambda do |request, _token_subject|
      user_id = request.session[:user_id]
      user_id && Mankai::Sockets::Identity.new(key: "user:#{user_id}", value: user_id)
    end
    config.allowed_origins = :same_origin
    config.channels = {"chat" => "channels.chat"}
  end
end
```

The authenticator reads `request.session`, so enable sessions. rack-session needs a secret of at
least 64 bytes:

```ruby
# config/app.rb
config.actions.sessions = :cookie, {secret: settings.session_secret}
```

Mount the endpoint:

```ruby
# config/routes.rb
mount Hanami.app["sockets.endpoint"], at: "/sockets"
```

The endpoint is a plain Rack app inside the app's middleware stack, so sessions, logging and
security middleware run for the upgrade request. It needs a server with Rack full hijack, such as
Puma. Then [load the browser client](#loading-the-client).

The provider registers these components:

| Key | What it is |
|---|---|
| `sockets.endpoint` | The Rack app to mount |
| `sockets.broadcaster` | Publishes to a stream; inject it where you broadcast |
| `sockets.server` | Owns this process's connections; `disconnect` lives here |
| `sockets.backend` | The configured backend |
| `sockets.channels` | The channel map built from `config.channels` |
| `sockets.tokens` | Issues and verifies tokens; only registered when `token_secret` is set |

The provider validates its settings when it starts, so mistakes fail at boot with
`Mankai::Sockets::ConfigurationError`. Starting it builds objects only: threads and database
connections start with the first websocket.

### Provider settings

| Setting | Default | Description |
|---|---|---|
| `backend` | `:memory` | `:memory`, a backend object, or a factory such as `Mankai::Sockets::SQL.backend(...)` |
| `authenticator` | `nil` | `->(request, token_subject) { Identity or nil }`. Required unless `allow_anonymous` |
| `allow_anonymous` | `false` | Accept clients the authenticator returns `nil` for, each with its own anonymous identity |
| `allowed_origins` | `nil` | Required. `:same_origin` or an Array of origins; see [Allowed origins](#allowed-origins) |
| `token_secret` | `nil` | At least 32 bytes. Enables [tokens](#tokens) and registers `sockets.tokens` |
| `channels` | `{}` | Required. Public channel name => container key, such as `{"chat" => "channels.chat"}` |
| `max_frame_size` | `65_536` | Largest inbound frame in bytes; larger ones close the connection with 1009 |
| `max_payload_size` | `60_000` | Largest broadcast, and largest `data` in a `subscribed` frame, in bytes of JSON |
| `max_subscriptions` | `100` | Subscriptions per connection; one more closes it with 4429 |
| `max_buffered_bytes` | `1_048_576` | Unsent bytes per connection before it's closed as a slow consumer (4008) |
| `max_connections_per_identity` | `20` | Connections per identity key, per process; one more closes with 4430 |
| `hello_timeout` | `10` | Seconds a client has to send `hello` (4408) |
| `heartbeat_interval` | `15` | Seconds between server pings; silent connections close after twice this (4000) |
| `executor_threads` | `4` | Threads that run the authenticator and channel code |
| `logger_key` | `"logger"` | Container key of the logger, if registered |
| `notifications_key` | `"notifications"` | Container key of the dry-monitor bus for [events](#events) |
| `clock` | `-> { Time.now.utc }` | Current UTC time; replace it in tests |

Channel code runs on the executor threads, so a database pool needs at least `executor_threads`
connections for channels that query, plus one for the SQL backend's listener.

## Channels

Channels are stateless container components. Declare their params, choose streams in `subscribe`,
and dispatch actions in `receive` yourself. Put business logic in an operation and inject it:

```ruby
# app/channels/chat.rb
module Bookshelf
  module Channels
    class Chat < Bookshelf::Channel
      include Deps["operations.post_message"]

      params do
        required(:room).filled(:integer)
      end

      def subscribe(subscription)
        room = subscription.params[:room]
        return Failure(:not_allowed) unless room > 0

        Success(streams: [Mankai::Sockets::Stream.of("chat", room)], data: {room: room})
      end

      def receive(subscription, message)
        case message.name
        when "speak"
          post_message.call(
            room: subscription.params[:room],
            body: message.data[:body],
            user_id: subscription.identity.value
          )
        else
          Failure(:unknown_action)
        end
      end

      def unsubscribe(subscription)
      end
    end
  end
end
```

`config.channels` lists every channel a client can reach; there is no discovery. Keys are container
keys: `"channels.chat"` for `app/channels/chat.rb`, or `"admin:channels.reports"` for a channel in
the `admin` slice. The provider checks each key at boot without building the channel, so a channel
may inject components the provider registers, such as `sockets.broadcaster`.

Params and action data are symbol-keyed hashes. Without a `params` block, a subscription must
send no params.

### What the client receives

`subscribe` returns:

- `Success(streams: [...])`: required. The streams this subscription listens to. The client gets
  `subscribed` and its `connected(data)` callback runs.
- `Success(streams: [...], data: {...})`: `data` goes only to this subscriber, in its `subscribed`
  frame.
- `Failure(reason)`: the client gets `rejected` and its `rejected(reason)` callback runs.

`receive` returns:

- `Success(data: {...})`: the client's `perform` promise resolves with `data`.
- `Success()` or `Success` with any other value: `perform` resolves with `undefined`.
- `Failure(reason)`: `perform` rejects.

Your reason never reaches the client. The wire carries a generic reason instead:

| Situation | Frame | Reason |
|---|---|---|
| `subscribe` returned `Failure`, or raised | `rejected` | `unauthorized` |
| Unknown channel, invalid params, or `streams:` isn't an Array of `Stream`s | `rejected` | `invalid` |
| `subscribed` data over `max_payload_size` | `rejected` | `internal` |
| `receive` returned `Failure` | `error` | `unauthorized` |
| `receive` raised | `error` | `internal` |
| An action for a subscription that doesn't exist | `error` | `invalid` |

`error` is only sent when the client's action carried a `ref`; the browser client always sends
one. Exceptions go to the `mankai.sockets.error` event.

`unsubscribe` runs when the subscription ends, including when the connection closes. Its return
value is ignored.

### Returning an operation's result

A dry-operation's `call` wraps its return value in `Success`, so a method that ends with
`return Failure(...)` produces `Success(Failure(...))` and the client gets an ack. Use `step`,
which stops at the first `Failure`:

```ruby
# app/operations/post_message.rb
module Bookshelf
  module Operations
    class PostMessage < Bookshelf::Operation
      include Deps["sockets.broadcaster"]

      def call(room:, body:, user_id:)
        body = step validate(body)
        step broadcaster.call(Mankai::Sockets::Stream.of("chat", room), body: body, user_id: user_id)
      end

      private

      def validate(body)
        text = body.to_s.strip
        text.empty? ? Failure(:empty_body) : Success(text)
      end
    end
  end
end
```

`call` now returns `Success(message id)` or `Failure(:empty_body)`, which the channel can return as
is.

## Broadcasting

```ruby
# In an action, job or operation:
include Deps["sockets.broadcaster"]

broadcaster.call(Mankai::Sockets::Stream.of("chat", room), body: "Hello", user_id: user.id)
```

`call` returns `Success(message id)`, or `Failure(:too_large)` when the JSON is over
`max_payload_size`. It raises `ArgumentError` when the stream isn't a `Stream` or the data isn't a
Hash. Every subscription whose channel selected that stream receives the data in a `message` frame.

`Stream.of` joins its parts with `":"`. Parts are Strings, Symbols or Integers and can't contain
`":"`. A stream name is at most 255 bytes, and names starting with `mankai.` are reserved.

With the memory backend, a broadcast reaches connections in the same process only; a job running
in a worker process reaches nobody. Use the [SQL backend](#backends) to cross processes.

## Different messages for different subscribers

There is no per-delivery filter: running app code for every recipient would hide work and make
reloading unsafe. Choose the audience when the subscription is accepted instead:

```ruby
streams = [Mankai::Sockets::Stream.of("chat", room)]
streams << Mankai::Sockets::Stream.of("chat", room, "admins") if admin?
Success(streams: streams)
```

Then broadcast to the audience stream that should receive the message.

## Authentication

The authenticator is called once per connection, on `hello`, on an executor thread. It receives
the `Rack::Request` of the upgrade request, so cookies and `request.session` work, and the verified
token subject or `nil`. Return a `Mankai::Sockets::Identity` to accept the connection, or `nil` to
close it with 4401. An exception also closes with 4401 and is reported as an `error` event.

`Identity.new(key:, value:)`: the key is a non-empty String that groups a person's connections for
`max_connections_per_identity` and `disconnect`, such as `"user:42"`. The value is yours, never sent
to a client, and available as `subscription.identity.value`.

Session authentication needs `config.actions.sessions` in `config/app.rb`, and the browser must
send the session cookie, which it does for a same-origin websocket.

`config.allow_anonymous = true` accepts clients the authenticator returns `nil` for. Each gets its
own `anonymous:<session id>` identity. Use it in development or for public feeds only.

### Tokens

Tokens are for clients that can't send the session cookie, such as a socket on another host. A
token is a short-lived signed subject. Add a setting for the secret:

```ruby
# config/settings.rb
module Bookshelf
  class Settings < Hanami::Settings
    setting :session_secret, constructor: Types::String.constrained(min_size: 64)
    setting :sockets_token_secret, constructor: Types::String.constrained(min_size: 32)
  end
end
```

Pass it to the provider, and use the subject in the authenticator. The subject is always a String:

```ruby
# config/providers/sockets.rb
configure do |config|
  config.token_secret = Hanami.app.settings.sockets_token_secret
  config.authenticator = lambda do |request, token_subject|
    user_id = token_subject || request.session[:user_id]
    user_id && Mankai::Sockets::Identity.new(key: "user:#{user_id}", value: user_id)
  end
  # ...
end
```

Issue tokens from an action:

```ruby
# config/routes.rb
get "/sockets/token", to: "sockets.token"
mount Hanami.app["sockets.endpoint"], at: "/sockets"
```

```ruby
# app/actions/sockets/token.rb
module Bookshelf
  module Actions
    module Sockets
      class Token < Bookshelf::Action
        include Deps["sockets.tokens"]

        def handle(request, response)
          user_id = request.session[:user_id]
          halt 401 unless user_id

          response.headers["Cache-Control"] = "no-store"
          response.format = :txt
          response.body = tokens.issue(user_id, expires_in: 60)
        end
      end
    end
  end
end
```

`issue(subject, expires_in: 60)` converts the subject with `to_s`, so `issue(current_user.id)`
works; a `nil` or empty subject raises `ArgumentError`. Give the client a function, so it fetches a
fresh token before every connect and reconnect:

```js
const consumer = createConsumer("/sockets", {
  token: async () => {
    const response = await fetch("/sockets/token", {credentials: "same-origin"});
    if (!response.ok) throw new Error(`token request failed (${response.status})`);
    return response.text();
  },
});
```

Tokens are at most 2048 bytes. An invalid or expired token closes the connection with 4401, and so
does any token when `token_secret` isn't set.

## Allowed origins

`config.allowed_origins` is required. Use `:same_origin`, an exact origin such as
`"https://example.com"`, or a subdomain wildcard such as `"https://*.example.com"` (the bare
domain must be listed separately). An exact origin matches scheme, host and port. There is no
"allow all" value and a missing `Origin` is refused. Patterns are parsed when the provider starts;
invalid ones fail at boot.

## Browser client

### Loading the client

The client is a single ES module with no dependencies. Load your page code as a module file, not
an inline `<script>`: Hanami's default Content Security Policy (`script-src 'self'`) blocks inline
scripts.

Without hanami-assets, the installer puts the client in `public/js`. Hanami doesn't serve
`public/` on its own, so add `Rack::Static` for that directory (in production, your proxy can
serve it instead):

```ruby
# config/app.rb
require "hanami"
require "rack/static"

module Bookshelf
  class App < Hanami::App
    config.middleware.use Rack::Static, urls: ["/js"], root: File.expand_path("../public", __dir__)
  end
end
```

```js
// public/js/chat.js
import {createConsumer} from "./mankai-sockets.js";
```

```erb
<%# app/templates/chat/show.html.erb %>
<script type="module" src="/js/chat.js"></script>
```

With hanami-assets, the installer puts the client in `app/assets/js`. Import it from your entry
point, and the asset build bundles it into the script your layout's `javascript_tag "app"` loads:

```js
// app/assets/js/app.js
import {createConsumer} from "./mankai-sockets.js";
```

Run the installer again after upgrading the gem to copy the new client.

### Using the client

```js
const consumer = createConsumer("/sockets", {
  token: async () => (await fetch("/sockets/token", {credentials: "same-origin"})).text(), // optional
  reconnect: {minDelay: 500, maxDelay: 30_000},
  logger: console, // optional; off by default
});

const subscription = consumer.subscriptions.create(
  {channel: "chat", params: {room: 42}},
  {
    connected(data) {},     // subscribed; data is the channel's optional data
    received(data) {},      // a broadcast
    rejected(reason) {},    // "invalid", "unauthorized" or "internal"; the subscription is gone
    disconnected() {},      // the connection dropped after this subscription was accepted
  },
);

consumer.connect(); // nothing opens before this call
```

`perform(name, data)` sends an action and returns a promise. It rejects with `not connected` until
the server has welcomed the connection, so call it from `connected` or a later user event, not
right after `connect()`:

```js
{
  async connected() {
    await subscription.perform("speak", {body: "hi"});
  },
}
```

The promise resolves with the channel's `Success(data:)`, or rejects with an `Error` whose message
is the generic reason. Pending promises reject when the connection drops.

`subscription.unsubscribe()` ends one subscription. `consumer.close()` closes the connection for
good: a closed consumer never reconnects, and `connect()` does nothing; create a new consumer
instead.

The URL is a path such as `"/sockets"` (the scheme follows the page: `wss:` on `https:`) or a
`ws://` or `wss://` URL. Anything else, including `http://`, is logged and nothing connects. The URL
may also be a function, called on every connect.

The client answers `ping` with `pong`, reconnects with full-jitter backoff (reset after each
successful connection), and re-sends its subscriptions after a reconnect, except ones that were
rejected or unsubscribed. It does not reconnect after close codes 4400, 4401, 4429 or 4430, since
the next attempt would fail the same way.

## HTTP responses

Before the upgrade, the endpoint answers:

| Status | When |
|---|---|
| 426 Upgrade Required | A plain HTTP request, not a websocket upgrade |
| 403 Forbidden | The `Origin` isn't allowed (also a `mankai.sockets.reject` event) |
| 400 Bad Request | The client didn't offer the `mankai.sockets.v1` subprotocol |
| 501 Not Implemented | The server doesn't support Rack full hijack |

## Disconnecting people

```ruby
Hanami.app["sockets.server"].disconnect("user:42")
```

`disconnect` publishes a control message through the backend, and every process that receives it
closes that identity's sessions with 4401. It works from a process that serves no sockets, such as
a job worker, but only the SQL backend carries it to other processes: with `:memory` it reaches
this process only.

`max_connections_per_identity` is enforced per process; behind a load balancer each process applies
it separately.

## Limits and close codes

The limits are the provider settings above. The server pings every `heartbeat_interval`, sends a
WebSocket ping for proxies, and closes connections it hasn't heard from in twice that interval.
Close codes and their generic reasons are listed in
[PROTOCOL.md](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-sockets/PROTOCOL.md#close-codes).

## Events

Events go on the app's `notifications` bus (the `notifications_key` setting). They carry ids,
names and byte counts, never tokens, params or message data:

| Event | Payload |
|---|---|
| `mankai.sockets.connect` | `session_id`, `identity_key` |
| `mankai.sockets.disconnect` | `session_id`, `identity_key`, `code` |
| `mankai.sockets.subscribe` | `session_id`, `channel`, `subscription_id` |
| `mankai.sockets.unsubscribe` | `session_id`, `subscription_id` |
| `mankai.sockets.reject` | `session_id`, `subscription_id`, `reason`; or `origin`, `reason: :origin` from the endpoint |
| `mankai.sockets.action` | `session_id`, `channel`, `subscription_id`, `action`, `outcome` (`:success`, `:failure` or `:error`) |
| `mankai.sockets.broadcast` | `stream`, `bytes` |
| `mankai.sockets.error` | `exception`, and `session_id` when it came from a connection |

The events are registered when the provider starts, so subscribe in an `after(:start)` hook:

```ruby
# config/providers/sockets.rb
Hanami.app.register_provider(:sockets, namespace: true, from: :mankai_sockets, source: :sockets) do
  configure do |config|
    # ...
  end

  after(:start) do
    target["notifications"].subscribe(:"mankai.sockets.error") do |event|
      target["logger"].error(event[:exception])
    end
  end
end
```

## Testing

Channels are components, so build one with its dependencies and call `subscribe` and `receive`
directly. `RecordingBroadcaster` records broadcasts instead of sending them:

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

- `subscription_for(params:, identity:, id:, channel:)` and `message(name, data)` build the inputs.
- `have_broadcast(stream, data = nil)` matches a recorded broadcast to that stream. `data` is a Hash
  compared with `==`, or a matcher such as `a_hash_including`; leave it out to match any data.
- `assert_broadcast(broadcaster, stream, data = nil)` is the Minitest equivalent. It raises
  `Minitest::Assertion` when Minitest is loaded, and `RuntimeError` otherwise.

Use the `:memory` backend in the test environment. Backend authors can use the shared examples in
`mankai/sockets/testing/backend_examples`.

## Backends

| Backend | Reaches | Use |
|---|---|---|
| `:memory` | Connections in the same process | Development, tests, a single Puma process |
| `Mankai::Sockets::SQL.backend(...)` | Every process using the database | Several Puma workers or servers, broadcasts from jobs ([mankai-sockets-sql](https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-sockets-sql)) |

The memory backend delivers synchronously, inside `publish`, on the caller's thread.

A backend is an object with these methods; `config.backend` accepts it directly, or a factory that
responds to `call(context)` and returns one:

| Method | Contract |
|---|---|
| `publish(stream_name, payload)` | Store or send the JSON String `payload`; return an Integer id. Must work before `start` |
| `subscribe(stream_name, listener)` | Call `listener.call(broadcast)` for each message on that stream |
| `unsubscribe(stream_name, listener)` | Stop calling that listener |
| `start` | Start threads or connections; called with the first websocket in each process |
| `stop` | Stop them; called when the provider stops |

A `broadcast` is a `Mankai::Sockets::Broadcast` with `stream`, `id` and `payload`. Listeners must
not block, because they run on the backend's thread. The factory's `context` is a
`Mankai::Sockets::Context` with `container`, `instrumenter`, `logger`, `clock` and
`executor_threads`.

## Running sockets in a separate process

Sockets run inside your web process by default. To move them to their own process, start a second
Puma with the same `config.ru` and route `/sockets` to it at your proxy. It runs the whole
middleware stack, so session authentication keeps working.

If you authenticate with tokens only, the second process can serve the endpoint alone:

```ruby
# sockets.ru
require "hanami/boot"

run Hanami.app["sockets.endpoint"]
```

```bash
bundle exec puma sockets.ru -p 2301
```

This file skips the app's middleware, so `request.session` is empty there. With either setup,
broadcasts from the web process and from jobs reach the sockets process only through the SQL
backend.

## Requirements

Puma (or another server with Rack full hijack), Rack 3 and Ruby 3.3+.
