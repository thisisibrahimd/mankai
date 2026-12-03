<img src="../../assets/logo/mankai-logo.svg" alt="Mankai" width="72">

# mankai-cache-sql

A SQL store for [mankai-cache](../mankai-cache): entries live in a table, shared by every server
that uses the database. Works with PostgreSQL, MySQL 8+, MariaDB and SQLite.

## Setup

```ruby
# Gemfile
gem "mankai-cache"
gem "mankai-cache-sql"
```

Add the table's migration to your app, then run it:

```bash
bundle exec ruby -e 'require "mankai/cache/sql"; Mankai::Cache::SQL::Migration.install(root: ".")'
```

```bash
bundle exec hanami db migrate
```

The migration is yours to adapt. It is idempotent, so running it twice does no harm. Pass
`table: :my_cache` to `install` for another table name, and the same `table:` to the store.

```ruby
# config/providers/cache.rb
require "mankai/cache"
require "mankai/cache/sql"

Hanami.app.register_provider(:cache, from: :mankai_cache) do
  configure do |config|
    config.store = Hanami.env?(:test) ? :null : Mankai::Cache::SQL.store(max_age: 7 * 86_400)
  end
end
```

### SQLite

By default, a SQLite connection waiting for a lock holds Ruby's global lock, so every other thread in the process (web requests, background expiry) stops for up to 5 seconds. Tell the connection to wait without blocking other threads:

```ruby
# config/providers/db.rb
Hanami.app.configure_provider :db do
  config.gateway :default do |gw|
    gw.connection_options after_connect: ->(conn) { conn.busy_handler_timeout = 5000 }
  end
end
```

mankai-cache-sql leaves your connection as it is and prints a warning until it has an `after_connect`.

## Options

`Mankai::Cache::SQL.store(...)` takes:

| Option | Default | |
|---|---|---|
| `gateway` | `"db.gateway"` | A container key, a ROM gateway or a `Sequel::Database` |
| `table` | `:cache_entries` | |
| `max_age` | two weeks | Seconds to keep entries; `nil` keeps them until a size limit needs the room |
| `max_entries` | `nil` | |
| `max_size` | `nil` | Bytes of keys and values |
| `expiry_batch_size` | `100` | How many of the oldest entries each expiry pass looks at |
| `expiry` | `:thread` | `:inline` runs expiry passes in the writing thread instead |
| `on_error` | warns | Called with errors from background expiry passes |

### A separate database

A cache table grows and churns, so it can be worth keeping out of the app's database. Add a
gateway for it in Hanami's database config (e.g. `config.gateway :cache`, connected with its own
URL), create the table there, and point the store at it:

```ruby
config.store = Mankai::Cache::SQL.store(gateway: "db.gateways.cache")
```

## How it works

- **Lookups.** Each row has `key_hash`, the first 8 bytes of the key's SHA-256 digest, with a
  unique index. Lookups use it, so the index stays small however long keys are. The full key is
  stored too and compared on read.
- **Writes** are one upsert (`ON CONFLICT` on PostgreSQL and SQLite, `ON DUPLICATE KEY` on
  MySQL and MariaDB), for one entry or many.
- **Increments** lock the row (`FOR UPDATE`, or an immediate transaction on SQLite). When there
  is no row yet and another process inserts one first, the increment retries on top of it.
- **Expiry.** Entries are not deleted when they expire: the cache checks expiry when it reads.
  Instead, after every `expiry_batch_size / 2` writes, an expiry pass looks at the oldest
  `expiry_batch_size` entries (by id, so no index on times is needed):
  - Over `max_entries` or `max_size`, it deletes all of them.
  - Otherwise it deletes those older than `max_age`.

  Passes delete up to twice as fast as entries are written, so the table stays near its limits.
  Counts and sizes are estimated (the span of ids, and the average size of the newest 1,000
  entries), so checking them stays cheap on large tables.
- An overwritten entry keeps its id, and so its place in that order: with `max_entries` or
  `max_size`, a key first written long ago may be deleted before newer keys.

`cache.cleanup` runs an expiry pass now. With `expiry: :thread`, `cache.close` (called when the
provider stops) waits for a running pass.
