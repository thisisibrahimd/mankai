<img src="../../assets/logo/mankai-logo.svg" alt="Mankai" width="72">

# mankai-cache

Caching for [Hanami](https://hanamirb.org) apps. The cache is a component you inject, and it
keeps entries in a store you choose: memory, files, or a SQL table with
[mankai-cache-sql](https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-cache-sql).

```ruby
# app/actions/books/show.rb
module Bookshelf
  module Actions
    module Books
      class Show < Bookshelf::Action
        include Deps["cache", "repos.book_repo"]

        def handle(request, response)
          id = request.params[:id]
          response[:book] = cache.fetch(["books", id], expires_in: 600) { book_repo.find(id)&.to_h }
        end
      end
    end
  end
end
```

The block's result is cached, so it has to be something the serializer can store. Cache plain
data such as `book.to_h`, not the struct a repo returns: see [Serializers](#serializers).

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
    config.store = Hanami.env?(:test) ? :memory : :file
    config.expires_in = 3600
  end
end
```

This registers `"cache"`, a `Mankai::Cache`; `include Deps["cache"]` wherever you need it. Tests
use the memory store, which starts empty in each process; clear it before each example (see
[Testing](#testing)).

### Settings

| Setting | Default | Description |
|---|---|---|
| `store` | `:memory` | `:memory`, `:file` or `:null`; a store object (responds to `read` and `write`); or a factory called with the container, such as `Mankai::Cache::SQL.store(...)`. Anything else raises `ConfigurationError`. |
| `store_options` | `{}` | Keyword options for a built-in store: `size:` for `:memory` (bytes, default `32 * 1024 * 1024`), `path:` for `:file` (default: the app's `tmp/cache`). Ignored for store objects and factories. |
| `namespace` | `nil` | Prefixed to every key (`"bookshelf:books/1"`), e.g. to share a store between apps. |
| `expires_in` | `nil` | Default lifetime of entries, in seconds. `nil` keeps them until the store evicts them. |
| `serializer` | `:marshal` | `:marshal`, `:json`, or an object with `dump` and `load`. See [Serializers](#serializers). |
| `compress` | `true` | Deflate large values, when that makes them smaller. |
| `compress_threshold` | `1024` | Smallest value, in bytes, that `compress` deflates. |
| `max_key_size` | `250` | Keys longer than this many bytes are shortened and given a SHA-256 suffix. |
| `notifications_key` | `"notifications"` | Container key of the dry-monitor bus that [events](#events) go to. Events are skipped when the container has no such key. |
| `clock` | `-> { Time.now }` | Returns the current Time, for expiry. |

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

cache.fetch(["books", id]) { book_repo.find(id).to_h }  # runs the block on a miss only
cache.fetch(key, force: true) { ... }                   # always runs it, and stores the result
cache.fetch(key, skip_nil: true) { ... }                # does not store nil

cache.write_multi({"a" => 1, "b" => 2})
cache.read_multi("a", "b", "c")              # => {"a" => 1, "b" => 2}
cache.fetch_multi("a", "b", "c") { |key| compute(key) }  # computes only "c"
cache.delete_multi(["a", "b"])               # => 2

cache.increment("signups")                   # => 1, atomically
cache.decrement("signups", 1)                # => 0

cache.cleanup                                # deletes expired entries (memory and file stores)
cache.clear                                  # deletes everything in the store
```

`write`, `write_multi`, `fetch` and `fetch_multi` take `expires_in:` (seconds) or `expires_at:`
(a Time), and `version:`. `read`, `read_multi` and `exist?` take `version:`.

`clear` deletes every entry in the store, including entries written under other namespaces. On
the SQL store, `cleanup` runs an expiry pass (see
[mankai-cache-sql](https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-cache-sql#how-it-works)).

### Keys

A key can be a String, Symbol, number, boolean, `nil`, Time or Date; an object with a
`cache_key` method; or an Array or Hash of those. Arrays are joined with "/", so
`["books", 1, :en]` is stored as `"books/1/en"`. Anything else raises
`Mankai::Cache::InvalidKeyError`, because `to_s` of most objects includes a memory address and
would never hit.

### Versions

An entry written with a version is a miss when read with another one, or with none. Versions are
compared as Strings, so `version: 3` and `version: "3"` match.

```ruby
cache.write("settings", settings, version: 3)
cache.read("settings", version: 3)   # => settings
cache.read("settings", version: 4)   # => nil
```

Objects with a `cache_version` method supply it themselves, so a record's key can stay the same
while its version changes. In a Hanami app, add the methods to the struct class:

```ruby
# app/structs/book.rb
module Bookshelf
  module Structs
    class Book < Bookshelf::DB::Struct
      def cache_key = "books/#{id}"
      def cache_version = updated_at.to_i
    end
  end
end
```

```ruby
cache.fetch(book) { render_card(book) }   # recomputed after the book is updated
```

The struct is only the key here; the cached value is the String that `render_card` returns.

### Recomputing popular entries once

When a popular entry expires, every request that misses it would recompute it at the same time.
With `race_condition_ttl:`, the first caller writes the expired value back for that many
seconds and recomputes it; callers in the meantime get the old value:

```ruby
cache.fetch("homepage/stats", expires_in: 300, race_condition_ttl: 10) { expensive_stats }
```

## Caching parts of a page

Hanami generates `app/views/helpers.rb` and `app/views/context.rb`. Add the helper to the first
and the cache to the second:

```ruby
# app/views/helpers.rb
module Bookshelf
  module Views
    module Helpers
      include Mankai::Cache::ViewHelpers
    end
  end
end
```

```ruby
# app/views/context.rb
module Bookshelf
  module Views
    class Context < Hanami::View::Context
      include Deps["cache"]
    end
  end
end
```

Then wrap the fragment in a template:

```erb
<% books.each do |book| %>
  <%= cache ["v1", book] do %>
    <%= render "books/card", book: book %>
  <% end %>
<% end %>
```

The helper takes the same options as `fetch` and stores entries under `"views/"`. The key follows
the [key rules](#keys): `book` here needs a `cache_key` method (see [Versions](#versions)), or
the helper raises `InvalidKeyError`. Without one, use its id and update time:
`cache ["v1", "books", book.id, book.updated_at]`.

The key has to change whenever the HTML should:

- Put in the records the HTML shows, with their versions (or their update times).
- Add anything else the HTML depends on, such as the locale or the current user's role.
- Template changes are not tracked: bump a version in the key (`"v1"` above) when you change the
  markup.

Whole responses need nothing from this gem: Hanami responses already have `cache_control`,
`expires` and `fresh(etag:, last_modified:)` for HTTP caching.

## Stores

| | Memory | File | SQL ([mankai-cache-sql](https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-cache-sql)) | Null |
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

**Null** (`Stores::Null.new`) keeps nothing, so `fetch` always runs its block. Use it to turn
caching off in an environment.

**SQL** keeps entries in a table. Over `max_age` (two weeks by default), `max_entries` or
`max_size`, it deletes the oldest entries, a batch at a time. See
[mankai-cache-sql](https://github.com/thisisibrahimd/mankai/tree/main/gems/mankai-cache-sql).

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

`:marshal` (the default) round-trips Strings, numbers, Symbols, Times, Arrays, Hashes and
instances of your own named classes. It cannot dump ROM structs (the objects Hanami repos return),
Procs or IO objects. ROM builds struct classes at runtime, so Marshal cannot refer to them by name.
Writing one raises `Mankai::Cache::SerializationError`. Cache plain data instead:

```ruby
cache.fetch(["books", id]) { book_repo.find(id).to_h }        # a Hash
cache.fetch(["books", "count"]) { book_repo.count }           # an Integer
cache.fetch(["books", id, "card"]) { render_card(book) }      # a String
```

Anyone who can write to a `:marshal` store can make the app load arbitrary objects, so keep the
store private to the app. After a deploy, entries for classes that no longer exist are misses.

`:json` is safe to read from anywhere, but only round-trips plain data: Hashes come back with
String keys, and Symbols and Times come back as Strings. Other objects are written as their
`to_s`.

Any object with `dump(value)` returning a String and `load(string)` works too. Have `dump` raise
`TypeError` for values it can't handle, and the cache turns that into `SerializationError`.

## Events

The cache publishes events on the app's dry-monitor bus (Hanami registers it as
`"notifications"`). Event names are Symbols:

| Event | Payload |
|---|---|
| `:"mankai.cache.read"` | `key:`, `hit:` |
| `:"mankai.cache.read_multi"` | `keys:`, `hits:` (the keys that hit) |
| `:"mankai.cache.fetch"` | `key:`, `hit:` |
| `:"mankai.cache.write"` | `key:` |
| `:"mankai.cache.write_multi"` | `keys:` |
| `:"mankai.cache.delete"` | `key:` |
| `:"mankai.cache.delete_multi"` | `keys:` |
| `:"mankai.cache.increment"` | `key:`, `amount:` (negative for `decrement`) |
| `:"mankai.cache.clear"` | |
| `:"mankai.cache.cleanup"` | |

Keys are the stored strings, after namespacing. Every event also has `time:`, in milliseconds.
When the operation raises, the event has `exception:` too, and may lack `hit:`.

The events are registered when the cache provider starts; subscribing before that raises
`Dry::Events::InvalidSubscriberError`. Subscribe in the provider's `after(:start)` callback:

```ruby
# config/providers/cache.rb
require "mankai/cache"

Hanami.app.register_provider(:cache, from: :mankai_cache) do
  configure do |config|
    config.store = Hanami.env?(:test) ? :memory : :file
  end

  after(:start) do
    target["notifications"].subscribe(:"mankai.cache.fetch") do |event|
      payload = event.payload
      target["logger"].debug(
        "cache #{payload[:hit] ? "hit" : "miss"} #{payload[:key]} (#{payload[:time]}ms)"
      )
    end
  end
end
```

`event[:name]` raises `KeyError` for a key the payload lacks, so read optional keys from
`event.payload`.

## Errors

All errors inherit from `Mankai::Cache::Error`.

| Error | Raised when |
|---|---|
| `Mankai::Cache::ConfigurationError` | The provider or a store is set up wrongly: an unknown store or serializer, a `:file` store without a path outside Hanami, or a view context without the cache for the `cache` helper. |
| `Mankai::Cache::InvalidKeyError` | A key part is not a String, Symbol, number, boolean, `nil`, Time, Date, Array or Hash and has no `cache_key` method. |
| `Mankai::Cache::SerializationError` | The serializer can't dump a value, such as a ROM struct with `:marshal`. The original error is its `cause`. |

Data that can't be decoded on read (a removed class, another format, corruption) is a miss, not
an error.

## Testing

Use the memory store in tests and clear it before each example, so examples don't see each
other's entries:

```ruby
# spec/support/cache.rb
RSpec.configure do |config|
  config.before { Hanami.app["cache"].clear }
end
```

To test expiry without sleeping, build a cache with a clock you control and pass it to the
object under test:

```ruby
now = Time.utc(2026, 1, 1, 12)
cache = Mankai::Cache.new(clock: -> { now })

cache.write("a", 1, expires_in: 60)
now += 61
cache.read("a")   # => nil
```
