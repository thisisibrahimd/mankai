# How the cache works

The cache stores the result of expensive work under a key. The next request checks the key first and
skips the work when the value is there. This page explains the model and the store choices; the
[usage page](usage.md) shows the API.

## A cache is a component

Register the provider and inject `cache`:

```ruby
# config/providers/cache.rb
require "mankai/cache"

Hanami.app.register_provider(:cache, from: :mankai_cache) do
  configure do |config|
    config.store = Hanami.env?(:test) ? :memory : :file
    config.expires_in = 3600
  end
end
```

```ruby
# app/actions/books/show.rb
module Bookshelf
  module Actions
    module Books
      class Show < Bookshelf::Action
        include Deps["cache", "repos.book_repo"]

        def handle(request, response)
          id = request.params[:id]

          response[:book] = cache.fetch(["books", id], expires_in: 600) do
            book_repo.find(id)&.to_h
          end
        end
      end
    end
  end
end
```

`fetch` runs the block on a miss, stores the result and returns it. On a hit, the block doesn't run.

## What you can cache

The cache stores a copy of the value, encoded by a serializer. Cache plain data: Strings, numbers,
Arrays, Hashes, Times. The structs Hanami repos return can't be stored with the default `:marshal`
serializer, because ROM builds their classes at runtime, so cache `book.to_h` instead. Writing a
struct raises `Mankai::Cache::SerializationError`. See [Serializers](stores.md#serializers).

## Hits, misses and expiry

```text
fetch(key)
   │
   ├─ key present and fresh ──► return stored value (hit)
   │
   └─ missing or expired ──► run block ──► store ──► return value (miss)
```

An entry can expire by age (`expires_in` or `expires_at`), by version, by eviction from the store, or
when you delete it. A store can also evict entries under memory or size pressure.

## Stores

| Store | Shared between processes | Survives a restart | Evicts | Good for |
|---|---|---|---|---|
| Memory | No | No | Least recently used, over `size` | Development, single-process apps |
| File | On one machine | Yes | Only on `cleanup` | One server |
| SQL | Yes | Yes | Oldest first, by age (`max_age`, two weeks), count and size | Several servers |
| Null | — | — | — | Tests, turning caching off |

The memory store keeps entries in each Puma worker, so a value written by one worker is invisible to
the others. The file store is shared by processes on one machine. The SQL store is shared by every
server that uses the database.

The full store behaviour is in [Stores and serialization](stores.md). The SQL store options are in
[Cache SQL](../sql/cache.md).

## The cache is not HTTP caching

Mankai caches the work that produces a value or a page fragment. Hanami already handles HTTP caching
on responses with `cache_control`, `expires` and `fresh(etag:, last_modified:)`.

Use HTTP caching when the browser or a proxy can reuse the whole response. Use Mankai when the app
can reuse an expensive query, API call or rendered fragment.

## When to use the cache

Use it when:

- The same expensive result is requested repeatedly.
- A slightly old value is acceptable.
- The result is not specific to one user, or the key includes the user.

Don't use it when:

- The data must be exact on every read.
- The value is cheap to compute.
- One user's private output would land in a shared key.
- You need to invalidate on every write and can't express that in the key.

A cache miss must still produce a correct result. The cache is an optimization, not a source of
truth.

## Next

- [Cache data and views](usage.md): the API, keys, versions and invalidation.
- [Stores and serialization](stores.md): choose a store and serializer.
- [Cache reference](../../cache/index.md): every setting.
