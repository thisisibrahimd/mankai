# Add your first websocket channel

In this tutorial, you add a websocket endpoint and a chat channel to a Hanami app, build a page that
connects from the browser, and send a message that every open tab receives. You don't need
experience with Action Cable or other websocket libraries. Allow about 20 minutes.

The tutorial uses the memory backend, which is enough for one process. Add the SQL backend when
several Puma workers or servers must share broadcasts.

## Before you begin

You need:

- A Hanami 3 app that boots with `bin/dev`.
- A server with Rack full hijack. Puma, Hanami's default, supports it.
- Ruby 3.3 or later and Rack 3.

Run all commands from the app root. The examples use `Bookshelf` as the app module; replace it with
your app's module.

## Step 1: Add the gem

Add the sockets gem to your `Gemfile`:

```ruby
# Gemfile
gem "mankai-sockets", group: [:default, :cli]
```

The `:cli` group makes the `hanami sockets` commands available. Install the bundle:

```bash
bundle install
```

## Step 2: Install the browser client

Run the installer with the memory backend (the default, `--backend=sql`, also writes a database
migration):

```bash
bundle exec hanami sockets install --backend=memory
```

The installer copies the browser client into your app and prints the snippets you add in the next
steps. Where it copies the client depends on whether your app uses hanami-assets:

- With hanami-assets (the default for `hanami new`): `app/assets/js/mankai-sockets.js`.
- Without it: `public/js/mankai-sockets.js`.

## Step 3: Register the sockets provider

Create `config/providers/sockets.rb`:

```ruby
# config/providers/sockets.rb
require "mankai/sockets"

Hanami.app.register_provider(:sockets, namespace: true, from: :mankai_sockets, source: :sockets) do
  configure do |config|
    config.backend = :memory
    config.allow_anonymous = true
    config.allowed_origins = :same_origin
    config.channels = {"chat" => "channels.chat"}
  end
end
```

This registers `sockets.endpoint`, `sockets.broadcaster`, `sockets.server`, `sockets.backend` and
`sockets.channels`.

The settings mean:

- `:memory` keeps broadcasts inside this process. It's fine for development and tests.
- `allow_anonymous` accepts clients without checking who they are. Without it, the provider needs
  an authenticator. Replace it before production; see
  [Authentication](../guides/sockets/authentication.md).
- `:same_origin` accepts connections from the app's own pages. The setting is required; there is
  no "allow all".
- `channels` lists every channel the browser may use: the name the browser sends, mapped to the
  channel's container key. You write `channels.chat` in step 5. Until then the app won't boot,
  because the provider checks the key.

## Step 4: Mount the endpoint

Add the endpoint to `config/routes.rb`:

```ruby
# config/routes.rb
module Bookshelf
  class Routes < Hanami::Routes
    mount Hanami.app["sockets.endpoint"], at: "/sockets"
  end
end
```

The endpoint is a normal Rack app in the app's middleware stack, so sessions, logging and security
middleware run for websocket requests too.

## Step 5: Write a channel

Add a base class for your channels, like `app/action.rb` is for actions. It requires the gem, so
channels load wherever your app does:

```ruby
# app/channel.rb
# auto_register: false
require "mankai/sockets"

module Bookshelf
  class Channel < Mankai::Sockets::Channel
  end
end
```

Create `app/channels/chat.rb`. It registers as `channels.chat`, the key from step 3:

```ruby
# app/channels/chat.rb
module Bookshelf
  module Channels
    class Chat < Bookshelf::Channel
      include Deps["sockets.broadcaster"]

      params do
        required(:room).filled(:integer)
      end

      def subscribe(subscription)
        room = subscription.params[:room]
        Success(streams: [Mankai::Sockets::Stream.of("chat", room)], data: {room: room})
      end

      def receive(subscription, message)
        case message.name
        when "speak"
          broadcaster.call(
            Mankai::Sockets::Stream.of("chat", subscription.params[:room]),
            body: message.data[:body].to_s
          )
        else
          Failure(:unknown_action)
        end
      end
    end
  end
end
```

`subscribe` returns the streams this subscription listens to, plus optional `data` for the
browser. Returning `Failure(reason)` instead rejects the subscription.

`receive` handles one action from the browser. Here it broadcasts to the room's stream and returns
the broadcaster's result: `Success` acknowledges the action, and `Failure` makes it fail in the
browser.

The channel is a component, so it gets the broadcaster through `Deps`. In a real app, keep database
writes and other business logic in an operation and inject that instead; see
[Channels and broadcasting](../guides/sockets/channels.md).

## Step 6: Add a page

Add a route for the chat page next to the mount:

```ruby
# config/routes.rb
get "/chat", to: "chat.show"
mount Hanami.app["sockets.endpoint"], at: "/sockets"
```

Add the action and its view:

```ruby
# app/actions/chat/show.rb
module Bookshelf
  module Actions
    module Chat
      class Show < Bookshelf::Action
      end
    end
  end
end
```

```ruby
# app/views/chat/show.rb
module Bookshelf
  module Views
    module Chat
      class Show < Bookshelf::View
      end
    end
  end
end
```

And the template:

```erb
<%# app/templates/chat/show.html.erb %>
<h1>Chat</h1>

<div id="chat" data-room="1">
  <ul id="messages"></ul>
  <form id="chat-form">
    <input id="chat-input" type="text" autocomplete="off" disabled>
    <button type="submit" disabled>Send</button>
  </form>
  <p id="status">Connecting…</p>
</div>
```

Visit <http://localhost:2300/chat> to check the page renders. Nothing connects yet.

## Step 7: Connect from the browser

Hanami's default Content Security Policy blocks inline `<script>` tags, so the page's code goes in a
JavaScript file. Choose the tab that matches your app.

=== "With hanami-assets"

    The client is in `app/assets/js`, next to `app.js`, the entry point your layout loads with
    `javascript_tag "app"`. Import the client there; the asset build bundles it. `app.js` runs on
    every page, so start the chat only on the chat page:

    ```js
    // app/assets/js/app.js
    import {startChat} from "./chat.js";

    const chat = document.getElementById("chat");
    if (chat) startChat(chat);
    ```

    Create `app/assets/js/chat.js` with the code below, and make sure `bin/dev` runs the assets
    watcher, so the bundle is rebuilt.

=== "Without hanami-assets"

    The client is in `public/js`, which Hanami doesn't serve on its own. Serve that directory with
    `Rack::Static`:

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

    Load the page script at the end of the template:

    ```erb
    <%# app/templates/chat/show.html.erb %>
    <script type="module" src="/js/app.js"></script>
    ```

    ```js
    // public/js/app.js
    import {startChat} from "./chat.js";

    const chat = document.getElementById("chat");
    if (chat) startChat(chat);
    ```

    Create `public/js/chat.js` with the code below. Restart the server after changing
    `config/app.rb`.

The chat code is the same either way:

```js
// chat.js, next to mankai-sockets.js
import {createConsumer} from "./mankai-sockets.js";

export function startChat(root) {
  const room = Number(root.dataset.room);
  const messages = root.querySelector("#messages");
  const status = root.querySelector("#status");
  const form = root.querySelector("#chat-form");
  const input = root.querySelector("#chat-input");
  const button = form.querySelector("button");

  const setEnabled = (enabled) => {
    input.disabled = !enabled;
    button.disabled = !enabled;
  };

  const consumer = createConsumer("/sockets", {logger: console});

  const subscription = consumer.subscriptions.create(
    {channel: "chat", params: {room}},
    {
      connected(data) {
        status.textContent = `Joined room ${data.room}`;
        setEnabled(true);
      },
      received(data) {
        const item = document.createElement("li");
        item.textContent = data.body;
        messages.appendChild(item);
      },
      rejected(reason) {
        status.textContent = `Rejected: ${reason}`;
      },
      disconnected() {
        status.textContent = "Reconnecting…";
        setEnabled(false);
      },
    },
  );

  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    try {
      await subscription.perform("speak", {body: input.value});
      input.value = "";
    } catch (error) {
      status.textContent = `Not sent: ${error.message}`;
    }
  });

  consumer.connect();
}
```

Nothing opens until `consumer.connect()`. The form stays disabled until `connected` runs, because
`perform` fails with `not connected` until the server has accepted the connection. The client
answers server pings, reconnects with backoff, and re-sends its subscriptions after a reconnect.

## Step 8: Send a message

Reload <http://localhost:2300/chat> in two tabs. Each shows "Joined room 1". Type a message in one
tab and press Send: `receive` broadcasts it to `Stream.of("chat", 1)`, and both tabs list it.

## Verify your work

Check each item:

- The status changes to "Joined room 1" after the page loads.
- A message sent from one tab appears in every open tab.
- The network panel shows a `101 Switching Protocols` response for `/sockets`.
- Opening <http://localhost:2300/sockets> directly shows `Upgrade Required`: the endpoint is
  mounted.

If the status stays at "Connecting…", check the browser console. A failed import means the client
isn't served at the path the page asks for; a 403 means `allowed_origins` doesn't match the page;
the console logger shows the close code for a connection that closes right away.

## Optional: share broadcasts between processes

The memory backend only reaches subscriptions in the same process. A broadcast from a job worker,
or from `hanami console`, runs in another process and never reaches the browser. Before you run
more than one Puma worker, serve sockets from a separate process, or broadcast from elsewhere, add
`mankai-sockets-sql`:

```ruby
# Gemfile
gem "mankai-sockets", group: [:default, :cli]
gem "mankai-sockets-sql", group: [:default, :cli]
```

Install the table and migrate. The app needs a database configured with hanami-db:

```bash
bundle install
bundle exec hanami sockets install --backend=sql
bundle exec hanami db migrate
```

Point the provider at the SQL backend, and keep the other settings:

```ruby
# config/providers/sockets.rb
require "mankai/sockets"
require "mankai/sockets/sql"

Hanami.app.register_provider(:sockets, namespace: true, from: :mankai_sockets, source: :sockets) do
  configure do |config|
    config.backend = Mankai::Sockets::SQL.backend(gateway: "db.gateway")
    config.allow_anonymous = true
    config.allowed_origins = :same_origin
    config.channels = {"chat" => "channels.chat"}
  end
end
```

Restart `bin/dev`, open the chat page, and broadcast from a console:

```bash
bundle exec hanami console
```

```ruby
Hanami.app["sockets.broadcaster"].call(
  Mankai::Sockets::Stream.of("chat", 1),
  body: "Hello from the console"
)
```

The console inserts a row, and the web process's listener delivers it to the open tabs.

## Before you use websockets in production

- Authenticate connections with an authenticator; `allow_anonymous` is for the tutorial only.
- Set `allowed_origins` to the exact origins that may connect.
- Decide whether sockets run in the web process or a separate one. A separate process works with
  the SQL backend.
- Review the limits: frame size, payload size, subscriptions, connections per identity and heartbeat
  interval.

## What's next

- Read the [sockets guide](../guides/sockets/overview.md) for the full connection and
  backend model.
- [Authentication](../sockets/index.md#authentication): sessions and short-lived tokens.
- [Allowed origins](../sockets/index.md#allowed-origins): exact origins and subdomain wildcards.
- [Broadcasting](../sockets/index.md#broadcasting): streams and payload rules.
- [Running sockets in a separate process](../sockets/index.md#running-sockets-in-a-separate-process).
- Read the full [sockets reference](../sockets/index.md).
