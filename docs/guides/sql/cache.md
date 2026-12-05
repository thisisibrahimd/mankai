# Cache SQL

`mankai-cache-sql` stores cache entries in a database table, shared by every process and server that
uses the database. Use it when several Puma workers or several hosts must see the same cache.

## Install the table

Add the gem and create the migration:

```ruby
# Gemfile
gem "mankai-cache"
gem "mankai-cache-sql"
```

```bash
bundle exec ruby -e 'require "mankai/cache/sql"; Mankai::Cache::SQL::Migration.install(root: ".")'
bundle exec hanami db migrate
```

The migration is idempotent. Pass `table: :my_cache` to `install` for another table name, and the same
`table:` to the store. The migration belongs to your app, so you can adapt it.

## Configure the store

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

The store uses the app's default database gateway, so the app needs Hanami's database set up
(`DATABASE_URL`). Tests use the memory store here. To test against the table, use the SQL store in
tests too and call `Hanami.app["cache"].clear` before each example.

The options:

| Option | Default | Description |
|---|---|---|
| `gateway` | `"db.gateway"` | Container key, ROM gateway or `Sequel::Database` |
| `table` | `:cache_entries` | Table name; use the same `table:` as `Migration.install` |
| `max_age` | `14 * 86_400` (two weeks) | Seconds since an entry's last write after which expiry deletes it, whatever its `expires_in`; `nil` keeps entries until a size limit needs room |
| `max_entries` | `nil` | Most entries to keep (estimated) |
| `max_size` | `nil` | Most bytes of keys and values to keep (estimated) |
| `expiry_batch_size` | `100` | Oldest entries each expiry pass looks at; a pass runs every `expiry_batch_size / 2` writes |
| `expiry` | `:thread` | `:thread` runs expiry in a background thread; `:inline` runs it in the writing thread |
| `clock` | `-> { Time.now }` | Returns the current Time, for `created_at` and `max_age` |
| `on_error` | warns | Called with errors from background expiry |

Unknown options raise `ArgumentError` when the provider starts. See the
[Cache SQL reference](../../cache-sql/index.md#options).

## Use a separate database

A cache table grows and churns, so it can be worth keeping out of the app's database. Hanami
connects one database per gateway and reads a gateway's URL from `DATABASE_URL__<NAME>`:

```bash
# .env
DATABASE_URL=postgres://localhost/bookshelf
DATABASE_URL__CACHE=postgres://localhost/bookshelf_cache
```

`hanami db migrate` runs each gateway's migrations from its own directory, here
`config/db/cache_migrate`. Install the migration there, then create and migrate:

```bash
bundle exec ruby -e 'require "mankai/cache/sql"; Mankai::Cache::SQL::Migration.install(root: ".", gateway: :cache)'
bundle exec hanami db create
bundle exec hanami db migrate
```

Point the store at the gateway:

```ruby
config.store = Mankai::Cache::SQL.store(gateway: "db.gateways.cache")
```

In the test environment, Hanami adds `_test` to the database names in these URLs.

## How it works

- **Lookups.** Each row stores `key_hash`, the first 8 bytes of the key's SHA-256 digest, with a unique
  index. Lookups use it, so the index stays small however long keys are. The full key is stored and
  compared on read.
- **Writes.** One upsert (`ON CONFLICT` on PostgreSQL and SQLite, `ON DUPLICATE KEY` on MySQL and
  MariaDB), for one entry or many.
- **Increments.** `increment` locks the row (`FOR UPDATE`, or an immediate transaction on SQLite).
  If another process inserts the row first, the increment retries on top of it.
- **Expiry.** Entries aren't deleted when they expire; the cache checks expiry on read. After every
  `expiry_batch_size / 2` writes, an expiry pass looks at the oldest `expiry_batch_size` entries:
  - Over `max_entries` or `max_size`, it deletes all of them.
  - Otherwise it deletes entries older than `max_age`.

  Passes delete up to twice as fast as entries are written, so the table stays near its limits.
  Counts and sizes are estimated from the id span and the newest 1,000 entries, so checks stay cheap.

An overwritten entry keeps its id and its place in the expiry order. With `max_entries` or
`max_size`, a key first written long ago may be deleted before newer keys.

### Expiry caveats

- `max_age` counts from the entry's last write (`created_at`), and wins over `expires_in`: an entry
  written with `expires_in: 30 * 86_400` is still deleted after `max_age`. Set `max_age` at least as
  long as your longest `expires_in`, or `nil`.
- Expired entries stay in the table until a pass deletes them by age or size.
- Each pass looks only at the oldest `expiry_batch_size` entries. Keys that are rewritten often stay
  at the front with a fresh `created_at`. When the whole batch is such keys, passes delete nothing
  by age until `max_entries` or `max_size` is reached. With a few hot keys, set `max_entries` or
  `max_size`, or raise `expiry_batch_size` above the number of hot keys.

`cache.cleanup` runs an expiry pass immediately. With `expiry: :thread`, `cache.close` waits for a
running pass.

## SQLite

A SQLite connection waiting for a lock holds Ruby's global lock by default. Set a busy handler:

```ruby
# config/providers/db.rb
Hanami.app.configure_provider :db do
  config.gateway :default do |gw|
    gw.connection_options after_connect: ->(conn) { conn.busy_handler_timeout = 5000 }
  end
end
```

The gem leaves the connection as it is and logs a warning until it has an `after_connect`.

## Next

- [Stores and serialization](../cache/stores.md): compare the SQL store with memory and file.
- [Cache data and views](../cache/usage.md): keys, expiry and invalidation.
- [Cache SQL reference](../../cache-sql/index.md): every option.
