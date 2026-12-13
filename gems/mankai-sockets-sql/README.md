<img src="../../assets/logo/mankai-logo.svg" alt="Mankai" width="72">

# mankai-sockets-sql

mankai-sockets-sql is a backend for mankai-sockets that stores broadcasts in a database table, so
that they reach subscribers in other processes. Use it when you run several Puma workers or
servers, serve WebSocket connections from a separate process, or broadcast from a job worker or a
console.

This page is the reference for installing the backend, its options, its delivery behavior, and its
database requirements. For step-by-step instructions, see
[Broadcast across processes](https://github.com/thisisibrahimd/mankai/blob/main/docs/guides/sockets/sql-backend.md).
For the provider settings, see
[mankai-sockets](https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-sockets).

## Before you begin

Your app needs the following:

- mankai-sockets, set up as described in its
  [installation steps](https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-sockets#installation).
- hanami-db with a configured database, for example through `DATABASE_URL`. hanami-db registers
  the `db.gateway` component that the backend uses by default.
- PostgreSQL, MySQL, MariaDB, or SQLite.

## Installation

To install the backend, complete the following steps:

1. Add both gems to your `Gemfile`, in the `:default` and `:cli` groups. The `hanami` command
   loads only the `:cli` group, so the installer needs the SQL gem there to write the migration:

    ```ruby
    # Gemfile
    gem "mankai-sockets", group: [:default, :cli]
    gem "mankai-sockets-sql", group: [:default, :cli]
    ```

2. Install the bundle:

    ```bash
    bundle install
    ```

3. Generate the migration:

    ```bash
    bundle exec hanami sockets install --backend=sql
    ```

    The installer writes the `create_mankai_sockets_messages` migration to `config/db/migrate`. It
    also copies the browser client, as described in mankai-sockets. If the migration exists, the
    installer leaves it alone.

4. Run the migration:

    ```bash
    bundle exec hanami db migrate
    ```

    The migration is idempotent: if the table exists, it does nothing. To keep the table in a
    separate database, set the `gateway` option to a second gateway.

5. Require the SQL gem in the provider and set `config.backend`. Keep the rest of the provider
   configuration; it still needs `allowed_origins`, `channels`, and either an `authenticator` or
   `allow_anonymous = true`:

    ```ruby
    # config/providers/sockets.rb
    require "mankai/sockets"
    require "mankai/sockets/sql"

    Hanami.app.register_provider(:sockets, namespace: true, from: :mankai_sockets, source: :sockets) do
      configure do |config|
        config.backend =
          if Hanami.env?(:test)
            :memory
          else
            Mankai::Sockets::SQL.backend(gateway: "db.gateway")
          end
        config.authenticator = lambda do |request, _token_subject|
          user_id = request.session[:user_id]
          user_id && Mankai::Sockets::Identity.new(key: "user:#{user_id}", value: user_id)
        end
        config.allowed_origins = :same_origin
        config.channels = {"chat" => "channels.chat"}
      end
    end
    ```

    The test environment keeps the memory backend, so specs need neither the table nor a polling
    thread.

## Options

`Mankai::Sockets::SQL.backend(**options)` returns a backend factory for `config.backend`. It
accepts the following options:

| Option | Default | Description |
|---|---|---|
| `gateway` | `"db.gateway"` | The database: a container key, a gateway object that responds to `connection`, or a `Sequel::Database`. |
| `table` | `:sockets_messages` | The name of the messages table, as a `Symbol` or `String`. |
| `polling_interval` | `0.1` | The time between polls, in seconds. |
| `batch_size` | `500` | The most rows that one poll reads. |
| `retention` | `86_400` | How long to keep messages, in seconds. |
| `trim_every` | `100` | The number of publishes between trims. |
| `trim_batch_size` | `200` | The most rows that one trim deletes. |
| `trim` | `:thread` | Where trims run: `:thread` runs them on a background thread, and `:inline` runs them inside `publish`. |
| `silence_polling` | `true` | If `true`, the listener polls through a second connection pool without loggers, so polls stay out of the SQL log. If `false`, it polls through the app's pool. |
| `late_commit_window` | `5` | How long, in seconds, a transaction can stay open after it publishes and still have its message delivered. See [Late commits](#late-commits). |

Every number must be greater than zero. An unknown or invalid option raises
`Mankai::Sockets::ConfigurationError` when the provider starts.

## Behavior

### Publishing

`publish` inserts a row through the app's database connection, so it joins the caller's
transaction and rolls back with it. Publishing doesn't need a listener, so a job worker or a
console can broadcast without serving WebSocket connections.

Each row stores the following data:

- The stream name, and a signed integer made from the first 8 bytes of the name's SHA-256 digest.
- The payload, as JSON in a `TEXT` column. On MySQL and MariaDB, `TEXT` holds up to 65,535 bytes,
  which is why mankai-sockets sets `max_payload_size` to 60,000 by default.
- The time the row was created.

### Listening

A process that serves WebSocket connections starts one listener thread when it accepts its first
connection. In `:thread` trim mode, it also starts one trim thread. A process that only publishes,
such as a job worker, starts no listener. In `:thread` trim mode, it starts a trim thread the first
time it trims.

The listener polls the table for new rows on the streams that its connections watch. Each poll
also reads the IDs of the last `late_commit_window` seconds again, to find rows that committed
late; see [Late commits](#late-commits). Before it delivers a row, it checks the stored stream name, so a digest collision can't send a
message to the wrong stream. If a poll fails, the listener publishes a `mankai.sockets.error`
event and retries with a growing delay of up to 5 seconds.

### Delivery guarantees

Delivery is at most once. A process delivers only the messages published after it began to watch
a stream. It never replays stored rows, either when its listener starts or when a client subscribes
to a stream that no connection in that process was watching. The backend doesn't retry failed
deliveries, so don't use it for durable event delivery.

### Late commits

Because `publish` joins the caller's transaction, a message can get a lower ID than a message that
commits before it. The listener still delivers it if its transaction commits within
`late_commit_window` seconds of the publish: each poll reads the IDs above the highest ID that it
saw `late_commit_window` seconds earlier, and delivers the rows that it hasn't delivered yet. The
re-read uses the `[stream_hash, id]` index and fetches payloads only for new rows.

This has the following consequences:

- Subscribers receive messages in the order that their transactions commit, so a message's
  `stream_id` can be lower than the `stream_id` of a message that arrived before it.
- If a transaction stays open longer than `late_commit_window` after it publishes, its message can
  be lost. Publish near the end of long transactions, or raise `late_commit_window`. Each extra
  second re-reads one more second of watched IDs on every poll.
- The window relies on IDs that increase with each insert. On PostgreSQL, keep the ID sequence's
  `CACHE` at its default of 1: with a larger cache, each connection takes IDs from its own block.
- On SQLite, transactions commit in ID order, so no message commits late.

### Retention

Every `trim_every` publishes, the trimmer deletes up to `trim_batch_size` rows older than
`retention`, oldest first. To trim immediately, call `trim` on the backend:

```ruby
Hanami.app["sockets.backend"].trim
```

## Database requirements

A process that serves WebSocket connections needs a pool of at least `executor_threads`
connections for channel code that queries the database, plus one for the listener. With
`silence_polling`, the listener polls through a second pool built from the same settings, which
opens one more connection in each process that polls.

When the provider starts, the backend logs a warning for each of the following problems:

| Problem | Fix |
|---|---|
| The app's pool is smaller than `executor_threads` plus one. | Raise `max_connections` on the database URL. |
| A MySQL or MariaDB connection stores times in whole seconds. | Add `fractional_seconds=true` to the database URL. |
| A SQLite connection has no busy handler. | Add `after_connect: ->(conn) { conn.busy_handler_timeout = 5000 }` to the connection options. |

The backend never changes the app's connection settings. Each warning names the setting to change.

## Testing

Use the memory backend in your app's tests, as in the provider example in
[Installation](#installation).
