<img src="../../assets/logo/mankai-logo.svg" alt="Mankai" width="72">

# mankai-cache-sql

A SQL store for [mankai-cache](https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-cache): entries live in a table, shared by every server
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
    config.store = Hanami.env?(:test) ? :memory : Mankai::Cache::SQL.store(max_age: 7 * 86_400)
  end
end
```

The store uses the app's default database gateway (`"db.gateway"`), so the app needs Hanami's
database set up (`DATABASE_URL`). Tests use the memory store here; to test against the table,
use the SQL store in tests too and clear it before each example.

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

| Option | Default | Description |
|---|---|---|
| `gateway` | `"db.gateway"` | A container key (`"db.gateways.cache"` for a [separate database](#a-separate-database)), a ROM gateway or a `Sequel::Database`. |
| `table` | `:cache_entries` | The table's name. Use the same `table:` as `Migration.install`. |
| `max_age` | `14 * 86_400` (two weeks) | Seconds since an entry was last written after which expiry deletes it, whatever its `expires_in`. `nil` keeps entries until `max_entries` or `max_size` needs the room. |
| `max_entries` | `nil` | Most entries to keep (estimated). `nil` for no limit. |
| `max_size` | `nil` | Most bytes of keys and values to keep (estimated). `nil` for no limit. |
| `expiry_batch_size` | `100` | How many of the oldest entries each expiry pass looks at. A pass runs every `expiry_batch_size / 2` writes. |
| `expiry` | `:thread` | `:thread` runs expiry passes in a background thread; `:inline` runs them in the writing thread. |
| `clock` | `-> { Time.now }` | Returns the current Time, for `created_at` and `max_age`. |
| `on_error` | warns | Called with errors raised by background expiry passes. |

Unknown options raise `ArgumentError`, and a bad `gateway` or `expiry` raises
`Mankai::Cache::ConfigurationError`, when the provider starts.

### Expiry caveats

- `max_age` counts from the entry's last write (`created_at`), not from its `expires_in`. An
  entry written with `expires_in: 30 * 86_400` is still deleted after `max_age`. Set `max_age`
  at least as long as your longest `expires_in`, or `nil`.
- `expires_in` is checked on read, so an expired entry stays in the table until an expiry pass
  deletes it by age or size.
- A pass only looks at the oldest `expiry_batch_size` entries, by id. An overwritten entry keeps
  its id, so keys that are rewritten often (a counter, a popular fragment) stay at the front with
  a fresh `created_at`. When the whole batch is such keys, passes delete nothing by age, and
  entries behind them are only deleted once `max_entries` or `max_size` is reached. If you have
  a few hot keys, set `max_entries` or `max_size`, or raise `expiry_batch_size` above the
  number of hot keys.

### A separate database

A cache table grows and churns, so it can be worth keeping out of the app's database. Hanami
connects one database per gateway, and finds a gateway's URL in `DATABASE_URL__<NAME>`:

```bash
# .env
DATABASE_URL=postgres://localhost/bookshelf
DATABASE_URL__CACHE=postgres://localhost/bookshelf_cache
```

`hanami db migrate` runs each gateway's migrations from its own directory, here
`config/db/cache_migrate`. Install the migration there:

```bash
bundle exec ruby -e 'require "mankai/cache/sql"; Mankai::Cache::SQL::Migration.install(root: ".", gateway: :cache)'
bundle exec hanami db create
bundle exec hanami db migrate
```

Then point the store at the gateway:

```ruby
config.store = Mankai::Cache::SQL.store(gateway: "db.gateways.cache")
```

In the test environment, Hanami adds `_test` to the database names in these URLs.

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
