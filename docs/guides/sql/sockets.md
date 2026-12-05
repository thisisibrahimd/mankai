# Sockets SQL

`mankai-sockets-sql` carries broadcasts between processes through your database. Use it when more
than one Puma worker or server must deliver the same message, when sockets run in a separate
process, or when jobs broadcast from a worker.

## Install the table

Put both gems in the `:cli` group too. `hanami` only loads that group, so without it the installer
can't find the SQL gem and writes no migration:

```ruby
# Gemfile
gem "mankai-sockets", group: [:default, :cli]
gem "mankai-sockets-sql", group: [:default, :cli]
```

```bash
bundle install
bundle exec hanami sockets install --backend=sql
bundle exec hanami db migrate
```

The installer writes `create_mankai_sockets_messages` into `config/db/migrate`. The migration is
idempotent. The app needs hanami-db with a configured database (`DATABASE_URL`), which provides
`db.gateway`. Point `gateway:` at a second gateway to keep the table in a separate database.

## Configure the backend

Require the SQL gem and replace the backend. Keep the rest of the provider: it still needs
`allowed_origins`, `channels`, and an `authenticator` or `allow_anonymous`, or it fails at boot.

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

The test environment keeps the memory backend, so specs don't depend on the table or a polling
thread.

The main options:

| Option | Default | Meaning |
|---|---|---|
| `gateway` | `"db.gateway"` | Container key, gateway with `#connection`, or Sequel database |
| `table` | `:sockets_messages` | Table name |
| `polling_interval` | `0.1` | Seconds between polls |
| `batch_size` | `500` | Rows read per poll |
| `retention` | `86_400` | Seconds to keep messages |
| `trim_every` | `100` | Publishes between trims |
| `trim_batch_size` | `200` | Rows deleted per trim |
| `trim` | `:thread` | `:thread` or `:inline` |
| `silence_polling` | `true` | Poll with a quiet connection pool |

Unknown or invalid options raise at boot. The full table is in the
[Sockets SQL reference](../../sockets-sql/index.md#options).

## How it works

`publish` inserts a row on the app's connection, so it joins the caller's transaction and rolls back
with it. The row stores the first eight bytes of the stream name's SHA-256 digest as a signed integer,
and the payload as JSON in a TEXT column. MySQL limits that column to 65,535 bytes, which is why the
core gem's `max_payload_size` defaults to 60,000.

Each process starts one listener and, in `:thread` mode, one trim thread on its first socket. Each
listener polls the table for new ids on the streams it watches and checks the stored stream name before
delivering, so a digest collision can't send a message to the wrong stream.

Publishing works without a listener, so jobs can broadcast on their own.

## Delivery is at most once

A stream receives only messages published after it started being watched. When a listener starts,
it begins at the table's highest id, and when a browser subscribes to a stream nobody in that
process was watching, older rows for that stream are skipped, even though they are kept for
`retention`. Delivery isn't retried. Use the core gem's broadcast events for observability, and
don't rely on this backend for durable event delivery.

## Retention

Every `trim_every` publishes, the trimmer deletes up to `trim_batch_size` rows older than `retention`,
oldest first. Run it on demand with:

```ruby
Hanami.app["sockets.backend"].trim
```

## Database notes

Each process needs a pool of at least `executor_threads` connections plus one for the listener.
Warnings are logged at boot for:

- An app pool smaller than the executor threads plus one.
- MySQL connections without fractional seconds.
- SQLite connections without a busy handler.

The gem never changes the app's connection; it tells you how to fix it.

## Next

- [Channels and broadcasting](../sockets/channels.md): the broadcast API.
- [Operations and testing](../sockets/operations.md): separate processes and tests.
- [Sockets SQL reference](../../sockets-sql/index.md): every option.
