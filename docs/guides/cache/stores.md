# Stores and serialization

The cache does the key handling, expiry and encoding; a store keeps the encoded bytes. This page
helps you choose a store and a serializer, and covers the store interface for adapter authors.

## Choose a store

| Store | Shared between processes | Survives a restart | Evicts | Good for |
|---|---|---|---|---|
| Memory | No | No | Least recently used, over `size` | Development, single-process apps |
| File | On one machine | Yes | Only on `cleanup` | One server |
| SQL | Yes | Yes | Oldest first, by age (`max_age`, two weeks), count and size | Several servers |
| Null | — | — | — | Tests, turning caching off |

```ruby
config.store = :memory
config.store = :file
config.store = :null
config.store = Mankai::Cache::SQL.store(max_age: 7 * 86_400)
```

Built-in stores take options through `store_options`:

```ruby
config.store = :memory
config.store_options = {size: 64 * 1024 * 1024}

config.store = :file
config.store_options = {path: "/var/cache/app"}
```

## Memory

`Stores::Memory.new(size: 32 * 1024 * 1024)` keeps entries in a hash. Over `size` bytes, it evicts the
least recently used entries until it is at three quarters. Entries are kept encoded, so changing a
value you read never changes the cached copy. Each Puma worker has its own store.

## File

`Stores::File.new(path: "tmp/cache")` keeps one file per entry, named by the key's SHA-256 digest in
two levels of subdirectories. Writes go to a temporary file that is renamed into place, and `increment`
holds a lock file. Entries are only deleted when overwritten or when `cleanup` runs, so run
`cache.cleanup` from a recurring job if keys come and go.

With the provider, the path defaults to the app's `tmp/cache`.

## SQL

The SQL store keeps entries in a table shared by every process and server that uses the database. It
deletes old entries in the background, so you don't need a separate cleanup job. By default it
deletes entries two weeks after their last write, even ones written with a longer `expires_in`. See
[Cache SQL](../sql/cache.md) for the migration, options and expiry model.

## Null

`Stores::Null.new` keeps nothing, so `fetch` always runs its block. Use it in tests, or to turn
caching off in an environment without changing the code.

## Namespace and key limits

```ruby
config.namespace = "bookshelf"
config.max_key_size = 250
config.compress = true
config.compress_threshold = 1024
```

The namespace prefixes every key, so one store can be shared between apps. Keys longer than
`max_key_size` are shortened and given a SHA-256 suffix. Values at or above `compress_threshold` bytes
are deflated by default.

## Serializers

The serializer turns a Ruby value into bytes and back:

| Serializer | Round-trips | Trade-off |
|---|---|---|
| `:marshal` (default) | Strings, numbers, Symbols, Times, Arrays, Hashes and instances of your own named classes; not ROM structs, Procs or IO | Anyone who can write to the store can make the app load arbitrary objects |
| `:json` | Plain data only; hash keys come back as strings, symbols and times as strings, other objects as their `to_s` | Safe to read from a store you don't fully control |
| Custom | Whatever `dump(value)` and `load(string)` implement | You own the format and its compatibility |

The structs Hanami repos return can't be marshalled: ROM builds their classes at runtime, so
Marshal can't refer to them by name. Writing one raises `Mankai::Cache::SerializationError`. Cache
plain data instead:

```ruby
cache.fetch(["books", id]) { book_repo.find(id).to_h }    # a Hash
cache.fetch(["books", "count"]) { book_repo.count }       # an Integer
```

A custom serializer should raise `TypeError` for values it can't dump; the cache turns that into
`SerializationError`.

Keep a `:marshal` store private to the app. Use `:json`, or a custom serializer, when the store is
shared with anything you don't control. After a deploy, entries for classes that no longer exist are
misses.

## Write a store

A store keeps encoded entries under string keys. Include `Mankai::Cache::Store` and implement:

```ruby
read(key)                       # => String or nil
write(key, data, expires_at:)   # => true; expires_at is seconds since the epoch, or nil
delete(key)                     # => whether there was an entry
update(key) { |data| ... }      # atomically yields the current data (or nil) and writes the
                                #   [data, expires_at] the block returns
clear                           # deletes every entry
cleanup(now)                    # deletes entries expired at `now`, if the store keeps them
```

The module provides `read_multi`, `write_multi` and `delete_multi` one key at a time, and a `close`
that does nothing. Override them where your store can do better.

Check your store against the shared examples:

```ruby
require "mankai/cache/testing/store_examples"

RSpec.describe MyStore do
  subject(:store) { MyStore.new }

  it_behaves_like "a mankai-cache store"
end
```

## Next

- [Testing the cache](testing.md): test stores and cache behaviour.
- [Cache SQL](../sql/cache.md): the shared SQL store.
- [Cache reference](../../cache/index.md#stores): every store setting.
