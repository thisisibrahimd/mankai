# Channels and broadcasting

A channel decides who may subscribe, which streams they listen to, and what a client action does.
This page covers the channel API, streams and broadcast patterns.

## Define a channel

Channels live in `app/channels/` and inherit from your app's base class (see
[Setup](overview.md#setup)). They are components, so they get their collaborators through `Deps`:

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

        Success(
          streams: [Mankai::Sockets::Stream.of("chat", room)],
          data: {room: room}
        )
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

Register the channel name in the provider:

```ruby
# config/providers/sockets.rb
config.channels = {"chat" => "channels.chat"}
```

The browser subscribes with `channel: "chat"`. Only listed channels can be reached. A channel in a
slice uses the slice prefix: `{"reports" => "admin:channels.reports"}`.

The provider checks every key at boot without building the channel, so a channel may inject an
operation that injects `sockets.broadcaster`.

## `subscribe`

`subscribe` receives a `Subscription` with validated, symbol-keyed `params`, the connection's
`identity`, and an `id`. Return:

- `Success(streams: [...])`: required. The streams this subscription listens to.
- `Success(streams: [...], data: {...})`: `data` goes only to this subscriber, in its `subscribed`
  frame, and the browser's `connected(data)` callback receives it.
- `Failure(reason)`: the subscription is rejected and the browser's `rejected` callback runs.

Without a `params` block, a subscription must send no params; with invalid params it is rejected
before `subscribe` runs.

`unsubscribe` runs when the subscription ends, including when the connection closes. It's
optional, but useful for presence cleanup.

## `receive`

`receive` gets a `Message` with a `name` and symbol-keyed `data`. Dispatch on `message.name`
yourself, and put business logic in an operation or job. Return:

- `Success(data: {...})`: the browser's `perform` promise resolves with `data`.
- `Success()`, or `Success` with any other value: `perform` resolves with `undefined`.
- `Failure(reason)`: `perform` rejects.

## Failure reasons stay on the server

The reason in your `Failure` never reaches the browser, so it can't leak details. The client sees
a generic reason:

| What happened | The browser sees |
|---|---|
| `subscribe` returned `Failure`, or raised | `rejected("unauthorized")` |
| Unknown channel or invalid params | `rejected("invalid")` |
| `receive` returned `Failure` | `perform` rejects with `unauthorized` |
| `receive` raised | `perform` rejects with `internal` |

Log or instrument the real reason in your operation if you need it. Exceptions are published as
`mankai.sockets.error` events.

## Call an operation from `receive`

A channel can return an operation's result directly, as long as a `Failure` stays a `Failure`.
dry-operation wraps the return value of `call` in `Success`, so `return Failure(...)` inside `call`
arrives as `Success(Failure(...))`, and the browser gets an ack. Use `step`, which unwraps a
`Success` and stops at the first `Failure`:

```ruby
# app/operations/post_message.rb
module Bookshelf
  module Operations
    class PostMessage < Bookshelf::Operation
      include Deps["sockets.broadcaster"]

      def call(room:, body:, user_id:)
        body = step validate(body)
        step broadcaster.call(
          Mankai::Sockets::Stream.of("chat", room),
          body: body,
          user_id: user_id
        )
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

`call` returns `Success(message id)`, `Failure(:empty_body)` or `Failure(:too_large)`.

## Streams

A stream is built from parts joined with `":"`:

```ruby
Mankai::Sockets::Stream.of("chat", room)
Mankai::Sockets::Stream.of("chat", room, "admins")
```

Parts are Strings, Symbols or Integers and can't contain `":"`. A name is at most 255 bytes, and
names starting with `mankai.` are reserved. Each raises `ArgumentError`.

## Broadcast from anywhere

Inject the broadcaster in an action, job or operation:

```ruby
include Deps["sockets.broadcaster"]

broadcaster.call(
  Mankai::Sockets::Stream.of("chat", room),
  body: "Hello",
  user_id: user.id
)
```

`call` takes a `Stream` and a Hash, and returns `Success(message id)`, or `Failure(:too_large)` when
the JSON is over `max_payload_size` (60,000 bytes by default).

Publishing works without serving sockets, so a job can broadcast on its own. With the memory
backend, only connections in that process receive it: a job in a worker process reaches nobody.
Use the [SQL backend](../sql/sockets.md) to cross processes.

## Design the audience at subscription time

There is no per-delivery filter. Running app code for every recipient would hide work and make code
reloading unsafe. Choose the audience when the subscription is accepted:

```ruby
streams = [Mankai::Sockets::Stream.of("chat", room)]
streams << Mankai::Sockets::Stream.of("chat", room, "admins") if admin?
Success(streams: streams)
```

Then broadcast to the stream that should receive the message.

## Disconnect people

```ruby
Hanami.app["sockets.server"].disconnect("user:42")
```

Every process that receives the request closes that identity's connections with code 4401, and the
browser client doesn't reconnect. With the memory backend that's only the current process; with
the SQL backend it's every process, including from a job.

## Events

The app's `notifications` bus publishes `mankai.sockets.connect`, `disconnect`, `reject`,
`subscribe`, `unsubscribe`, `action`, `broadcast` and `error`. They carry ids, names and byte
counts, never tokens, params or message data. The `action` event has the action name and its
`outcome`: `:success`, `:failure` or `:error`.

The events are registered when the provider starts, so subscribe in an `after(:start)` hook:

```ruby
# config/providers/sockets.rb
Hanami.app.register_provider(:sockets, namespace: true, from: :mankai_sockets, source: :sockets) do
  configure do |config|
    # ...
  end

  after(:start) do
    target["notifications"].subscribe(:"mankai.sockets.action") do |event|
      target["logger"].info("socket action #{event[:channel]}.#{event[:action]}: #{event[:outcome]}")
    end
  end
end
```

The [Sockets reference](../../sockets/index.md#events) lists every payload.

## Next

- [Authentication and the browser](authentication.md): identities, tokens, origins and the client.
- [Operations and testing](operations.md): limits, separate processes and tests.
- [Sockets reference](../../sockets/index.md): every channel and provider setting.
