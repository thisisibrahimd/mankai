# Authentication and the browser

A websocket connection is only as trustworthy as its identity and origin checks. This page covers the
authenticator, tokens, allowed origins and the browser client.

## Authenticate the connection

The authenticator runs once per connection, on `hello`, with the `Rack::Request` from the upgrade
request and the verified token subject, or `nil`:

```ruby
# config/providers/sockets.rb
config.authenticator = lambda do |request, _token_subject|
  user_id = request.session[:user_id]
  user_id && Mankai::Sockets::Identity.new(key: "user:#{user_id}", value: user_id)
end
```

Return a `Mankai::Sockets::Identity` to accept the connection, or `nil` to reject it. A rejected
connection closes with code 4401, and the browser client doesn't retry. If the authenticator
raises, the connection is rejected the same way and the exception goes to the
`mankai.sockets.error` event.

The identity key groups a person's connections for the connection limit and `disconnect`, so make
it stable, such as `"user:42"`. The value is yours, is never sent to the browser, and is available
as `subscription.identity.value` in channels.

### Sessions

The request is a normal Rack request, so cookies and `request.session` work, but only when the app
has sessions enabled. Hanami doesn't enable them by default:

```ruby
# config/app.rb
module Bookshelf
  class App < Hanami::App
    config.actions.sessions = :cookie, {secret: settings.session_secret}
  end
end
```

```ruby
# config/settings.rb
module Bookshelf
  class Settings < Hanami::Settings
    # rack-session needs at least 64 bytes.
    setting :session_secret, constructor: Types::String.constrained(min_size: 64)
  end
end
```

The browser sends the session cookie with a same-origin websocket, so signing a user in through
your normal actions is enough.

## Tokens

Use tokens when the socket can't carry the session cookie, for example when sockets are served
from another host, or a separate process that serves only the endpoint. A token is a signed,
short-lived subject.

Add a secret of at least 32 bytes to your settings, and set `SOCKETS_TOKEN_SECRET` in the
environment:

```ruby
# config/settings.rb
setting :sockets_token_secret, constructor: Types::String.constrained(min_size: 32)
```

Pass it to the provider, and accept the token subject in the authenticator. The subject is always a
String, whatever you issued it with:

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

Setting `token_secret` registers `sockets.tokens`. Add a route and an action that issue a token to
the signed-in user:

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

`issue` accepts any subject that isn't `nil` or empty, such as an Integer id, and stores it as a
String. Keep `expires_in` short: the token is only checked when the connection opens.

Give the client a function, so it fetches a fresh token before every connect and reconnect:

```js
const consumer = createConsumer("/sockets", {
  token: async () => {
    const response = await fetch("/sockets/token", {credentials: "same-origin"});
    if (!response.ok) throw new Error(`token request failed (${response.status})`);
    return response.text();
  },
});
```

An invalid or expired token closes the connection with 4401, as does any token when
`token_secret` isn't set. Tokens are at most 2048 bytes.

## Anonymous clients

Set `config.allow_anonymous = true` to accept clients the authenticator returns `nil` for, or every
client when there is no authenticator. Each gets its own `anonymous:` identity. Use it in
development or for public read-only feeds; don't use it for private data.

## Allowed origins

`config.allowed_origins` is required:

```ruby
config.allowed_origins = :same_origin
config.allowed_origins = ["https://example.com"]
config.allowed_origins = ["https://example.com", "https://*.example.com"]
```

- `:same_origin` accepts the app's own origin.
- An exact origin must match scheme, host and port.
- A subdomain wildcard such as `https://*.example.com` doesn't match the bare domain; list it too.
- There is no "allow all" value.
- A missing `Origin` is refused.

A refused origin gets an HTTP 403 before the upgrade. Patterns are parsed when the provider starts;
invalid ones fail at boot.

## Load the browser client

The installer copies the client, a single dependency-free ES module, into your app. Put your page
code in a module file: Hanami's default Content Security Policy (`script-src 'self'`) blocks
inline `<script>` tags.

Without hanami-assets, the installer copies the client to `public/js/mankai-sockets.js`. Hanami
doesn't serve `public/` by itself, so add `Rack::Static` for it:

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

With hanami-assets, the installer copies the client to `app/assets/js/mankai-sockets.js`. Import it
from your entry point; the asset build bundles it into the script your layout already loads with
`javascript_tag "app"`:

```js
// app/assets/js/app.js
import {createConsumer} from "./mankai-sockets.js";
```

Run the installer again after you upgrade the gem, to copy the matching client.

## Use the browser client

```js
import {createConsumer} from "./mankai-sockets.js";

const consumer = createConsumer("/sockets", {
  reconnect: {minDelay: 500, maxDelay: 30_000},
  logger: console,
});

const subscription = consumer.subscriptions.create(
  {channel: "chat", params: {room: 42}},
  {
    async connected(data) {
      // The server accepted the subscription; actions can be sent from here on.
      await subscription.perform("speak", {body: "hi"});
    },
    received(data) {},
    rejected(reason) {},
    disconnected() {},
  },
);

consumer.connect();
```

Notes:

- Nothing opens until `consumer.connect()`.
- `perform` rejects with `not connected` until the server has welcomed the connection, so don't
  call it right after `connect()`. Call it from `connected`, or from a user event after it.
- `perform` resolves with the channel's `Success(data:)`, and rejects with a generic reason
  (`unauthorized`, `invalid` or `internal`) when the channel fails or raises.
- `connected` runs after every successful subscribe, including after a reconnect.
  `disconnected` runs when the connection drops, only for subscriptions the server accepted.
- `rejected(reason)` gets `invalid`, `unauthorized` or `internal`; the subscription is gone.
- The URL is a path such as `"/sockets"` or a `ws://` or `wss://` URL; `http://` URLs don't
  connect. It may also be a function, called on every connect.
- The client answers `ping` with `pong`, reconnects with full-jitter backoff, and re-sends its
  subscriptions, except rejected and unsubscribed ones.
- It doesn't reconnect after close codes 4400, 4401, 4429 or 4430.
- `subscription.unsubscribe()` ends one subscription. `consumer.close()` ends the consumer for
  good; create a new one to connect again.
- `logger` is optional and off by default.

## Next

- [Operations and testing](operations.md): limits, separate processes and tests.
- [Sockets reference](../../sockets/index.md#authentication): every authentication setting.
- [PROTOCOL.md](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-sockets/PROTOCOL.md):
  frames and close codes.
