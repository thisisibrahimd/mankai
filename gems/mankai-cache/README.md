<img src="../../assets/logo/mankai-logo.svg" alt="Mankai" width="72">

# mankai-cache

Caching for [Hanami](https://hanamirb.org) apps. The cache is a component you inject, and it
keeps entries in a store you choose: memory, files, or a SQL table with
[mankai-cache-sql](../mankai-cache-sql).

```ruby
class Books::Show < Hanami::Action
  include Deps["cache", "repos.book_repo"]

  def handle(request, response)
    id = request.params[:id]
    response[:book] = cache.fetch(["books", id], expires_in: 600) { book_repo.find(id) }
  end
end
```

## Setup

```ruby
# Gemfile
gem "mankai-cache"
```

```ruby
# config/providers/cache.rb
require "mankai/cache"

Hanami.app.register_provider(:cache, from: :mankai_cache) do
  configure do |config|
    config.store = Hanami.env?(:test) ? :null : :file
    config.expires_in = 3600
  end
end
```

This registers `"cache"`, a `Mankai::Cache`. Its settings:

| Setting | Default | |
|---|---|---|
| `store` | `:memory` | `:memory`, `:file` or `:null`; a store object; or a factory such as `Mankai::Cache::SQL.store(...)` |
| `store_options` | `{}` | Options for a built-in store, e.g. `{size: 64 * 1024 * 1024}` for `:memory`, `{path: "/var/cache/app"}` for `:file` |
| `namespace` | `nil` | Prefixed to every key, e.g. to share a store between apps |
| `expires_in` | `nil` | Default lifetime of entries, in seconds; `nil` keeps them until the store evicts them |
| `serializer` | `:marshal` | `:marshal`, `:json`, or an object with `dump` and `load` (see [Serializers](#serializers)) |
| `compress` / `compress_threshold` | `true` / `1024` | Deflate values of at least this many bytes |
| `max_key_size` | `250` | Longer keys are shortened and given a SHA-256 suffix |
| `notifications_key` | `"notifications"` | Container key of the notifications bus for [events](#events) |
| `clock` | `-> { Time.now }` | Override in tests |

Outside Hanami, build one directly:

```ruby
cache = Mankai::Cache.new(store: Mankai::Cache::Stores::Memory.new, expires_in: 300)
```

## Reading and writing

```ruby
cache.write("greeting", "hello", expires_in: 60)
cache.read("greeting")                       # => "hello"
cache.exist?("greeting")                     # => true
cache.delete("greeting")                     # => true

cache.fetch(["books", id]) { book_repo.find(id) }   # runs the block on a miss only
cache.fetch(key, force: true) { ... }               # always runs it, and stores the result
cache.fetch(key, skip_nil: true) { ... }            # does not store nil

cache.write_multi({"a" => 1, "b" => 2})
cache.read_multi("a", "b", "c")              # => {"a" => 1, "b" => 2}
cache.fetch_multi("a", "b", "c") { |key| compute(key) }  # computes only "c"
cache.delete_multi(["a", "b"])               # => 2

cache.increment("signups")                   # => 1, atomically
cache.decrement("signups", 1)                # => 0

cache.cleanup                                # deletes expired entries (memory and file stores)
cache.clear                                  # deletes everything in the store
```

`write` and `fetch` take `expires_in:` (seconds) or `expires_at:` (a Time), and `version:`.

### Keys

A key can be a String, Symbol, number, boolean, `nil`, Time or Date; an object with a
`cache_key` method; or an Array or Hash of those. Arrays are joined with "/", so
`["books", 1, :en]` is stored as `"books/1/en"`. Anything else raises
`Mankai::Cache::InvalidKeyError`, because `to_s` of most objects includes a memory address and
would never hit.

### Versions

An entry written with a version is a miss when read with another one. Objects with a
`cache_version` method supply it themselves, so a record's key can stay the same while its
version changes:

```ruby
module Bookshelf
  module Structs
    class Book < Bookshelf::DB::Struct
      def cache_key = "books/#{id}"
      def cache_version = updated_at.to_i
    end
  end
end

cache.fetch(book) { render_card(book) }   # recomputed after the book is updated
```

### Recomputing popular entries once

When a popular entry expires, every request that misses it would recompute it at the same time.
With `race_condition_ttl:`, the first caller writes the expired value back for that many
seconds and recomputes it; callers in the meantime get the old value:

```ruby
cache.fetch("homepage/stats", expires_in: 300, race_condition_ttl: 10) { expensive_stats }
```

## Caching parts of a page

Include the helper, and give your view context the cache:

```ruby
# app/views/helpers.rb
module Bookshelf
  module Views
    module Helpers
      include Mankai::Cache::ViewHelpers
    end
  end
end

# app/views/context.rb
module Bookshelf
  module Views
    class Context < Hanami::View::Context
      include Deps["cache"]
    end
  end
end
```

```erb
<% books.each do |book| %>
  <%= cache ["v1", book] do %>
    <%= render "books/card", book: book %>
  <% end %>
<% end %>
```

The helper takes the same options as `fetch` and stores entries under `"views/"`. The key has to
change whenever the HTML should:

- Put in the records the HTML shows, with their versions (or their update times).
- Add anything else the HTML depends on, such as the locale or the current user's role.
- Template changes are not tracked: bump a version in the key (`"v1"` above) when you change the
  markup.

Whole responses need nothing from this gem: Hanami responses already have `cache_control`,
`expires` and `fresh(etag:, last_modified:)` for HTTP caching.

## Stores

| | Memory | File | SQL ([mankai-cache-sql](../mankai-cache-sql)) | Null |
|---|---|---|---|---|
| Shared between processes | No | On one machine | Yes | — |
| Survives restarts | No | Yes | Yes | — |
| Evicts | Least recently used, over `size` | Only on `cleanup` | Oldest first, by age and size | — |
| Good for | Development, single-process apps | One server | Several servers | Tests, turning caching off |

**Memory** (`Stores::Memory.new(size: 32 * 1024 * 1024)`) keeps entries in a hash. Over `size`
bytes, it evicts the least recently used entries until it is at three quarters. Entries are kept
encoded, so changing a value you read never changes the cached copy. Each Puma worker has its
own.

**File** (`Stores::File.new(path: "tmp/cache")`) keeps one file per entry, named by the key's
SHA-256 digest in two levels of subdirectories (`ab/cd/abcd...`). Writes go to a temporary file
that is renamed into place, and `increment` holds a lock file. Entries are only deleted when they
are overwritten or when `cleanup` runs, so run `cache.cleanup` from a recurring job if keys come
and go. With the provider, the path defaults to the app's `tmp/cache`.

**Null** (`Stores::Null.new`) keeps nothing, so `fetch` always runs its block.

### Writing a store

A store keeps encoded entries (binary strings) under string keys; the cache does everything else.
Include `Mankai::Cache::Store` and implement:

```ruby
read(key)                       # => String or nil
write(key, data, expires_at:)   # => true; expires_at is seconds since the epoch, or nil
delete(key)                     # => whether there was an entry
update(key) { |data| ... }      # atomically yields the current data (or nil) and writes the
                                #   [data, expires_at] the block returns
clear                           # deletes every entry
cleanup(now)                    # deletes entries expired at `now`, if the store keeps them
```

The module provides `read_multi`, `write_multi` and `delete_multi` one key at a time, and a
`close` that does nothing; override them where your store can do better. Check your store
against the shared examples:

```ruby
require "mankai/cache/testing/store_examples"

RSpec.describe MyStore do
  subject(:store) { MyStore.new }

  it_behaves_like "a mankai-cache store"
end
```

## Serializers

`:marshal` (the default) caches any Ruby object, including your structs. Anyone who can write to
the store can make the app load arbitrary objects, though, so keep the store private to the app.
After a deploy, entries for classes that no longer exist are misses.

`:json` is safe to read from anywhere, but only round-trips plain data: Hashes come back with
String keys, and Symbols and Times come back as Strings.

Any object with `dump(value)` returning a String and `load(string)` works too.

## Events

With a dry-monitor bus registered as `"notifications"` (Hanami apps have one), the cache
publishes `mankai.cache.read`, `read_multi`, `fetch`, `write`, `write_multi`, `delete`,
`delete_multi`, `increment`, `clear` and `cleanup`. Payloads include `key:` (or `keys:`), and
`hit:` for reads and fetches.

```ruby
Hanami.app["notifications"].subscribe("mankai.cache.fetch") do |event|
  logger.debug("cache #{event[:hit] ? "hit" : "miss"} #{event[:key]} (#{event[:time]}ms)")
end
```
