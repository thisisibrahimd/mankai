<img src="../../assets/logo/mankai-logo.svg" alt="Mankai" width="72">

# mankai-sockets-sql

A database-backed backend for `mankai-sockets`, so broadcasts reach subscribers on other
processes: several Puma workers or servers, a separate sockets process, or a job worker that
broadcasts. Messages travel through a table that a polling listener reads and a trimmer prunes.

## Install

Both gems go in the `:cli` group, so `hanami sockets install` can load the SQL gem and write the
migration:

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

The installer writes `create_mankai_sockets_messages` into `config/db/migrate` (and copies the
browser client; see mankai-sockets). The migration is idempotent: an existing table is left alone.
Keep the table in the app's database, or put it in a separate one by pointing `gateway:` at a
second gateway.

The app needs hanami-db with a database configured, such as `DATABASE_URL`, so that `db.gateway`
exists.

## Configure the provider

Require the SQL gem and set the backend. Everything else stays as it is in a memory setup; the
provider still needs `allowed_origins`, `channels`, and an `authenticator` (or
`allow_anonymous = true`):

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

## Options

`Mankai::Sockets::SQL.backend(**options)` takes:

| Option | Default | Description |
|---|---|---|
| `gateway` | `"db.gateway"` | Container key, a gateway with `#connection`, or a `Sequel::Database` |
| `table` | `:sockets_messages` | Table name |
| `polling_interval` | `0.1` | Seconds between polls |
| `batch_size` | `500` | Rows read per poll |
| `retention` | `86_400` | Seconds to keep messages |
| `trim_every` | `100` | Publishes between trims |
| `trim_batch_size` | `200` | Rows deleted per trim |
| `trim` | `:thread` | `:thread` trims on a background thread; `:inline` trims inside `publish` |
| `silence_polling` | `true` | Poll with a second connection pool that has no loggers, so polls stay out of the SQL log |

Unknown or invalid options raise `Mankai::Sockets::ConfigurationError` at boot.

## How it works

`publish` inserts a row on the app's connection, so it joins the caller's transaction and rolls
back with it. It works without a listener, so a job worker or a console can broadcast without
serving sockets. The row stores the first eight bytes of the stream name's SHA-256 digest as a
signed integer and the payload as JSON in a TEXT column (65,535 bytes on MySQL, which is why the
core gem's `max_payload_size` defaults to 60,000).

Each process that serves sockets starts one listener and, in `:thread` mode, one trim thread with
its first websocket. The listener polls for new rows on the streams its connections watch, and
checks the stored stream name before delivering, so a digest collision can never send a message
to the wrong stream.

A stream receives only messages published after it started being watched. Rows kept for
`retention` are never replayed: not when a listener starts, and not when a client subscribes to a
stream nobody in that process was watching. Delivery is at most once and isn't retried, so don't
rely on this backend for durable event delivery.

## Database notes

The app's pool needs `executor_threads` connections for channel code that queries, plus one for
the listener. With `silence_polling`, the listener polls through a second pool built from the same
settings, which opens one more connection per process. Warnings are logged at boot for:

- An app pool smaller than the executor threads plus one. Raise `max_connections` on the database
  URL.
- MySQL or MariaDB connections without fractional seconds. Add `fractional_seconds=true` to the URL.
- SQLite connections without a busy handler.

The gem never changes the app's connection; it says how to fix it.

## Retention

Every `trim_every` publishes, the trimmer deletes up to `trim_batch_size` rows older than
`retention`, oldest first. Run it on demand with:

```ruby
Hanami.app["sockets.backend"].trim
```

## Tests

Use the `:memory` backend in your app's tests. This gem's own specs use SQLite by default; set
`DATABASE_URL` to run them on PostgreSQL, MySQL or MariaDB, and `make test/matrix` runs every
supported database.
