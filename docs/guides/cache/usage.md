# Cache data and views

This page covers the cache API, key design, invalidation and the view helper. Read
[How the cache works](overview.md) first.

## Read, write and fetch

```ruby
cache.write("greeting", "hello", expires_in: 60)
cache.read("greeting")                       # => "hello"
cache.exist?("greeting")                     # => true
cache.delete("greeting")                     # => true

cache.fetch(["books", id]) { book_repo.find(id).to_h }  # plain data, not the struct
cache.fetch(key, force: true) { ... }        # always run the block and store the result
cache.fetch(key, skip_nil: true) { ... }     # don't store nil
```

`write`, `write_multi`, `fetch` and `fetch_multi` accept `expires_in:` (seconds), `expires_at:` (a
`Time`) and `version:`. `read`, `read_multi` and `exist?` accept `version:`.

Cache plain data. Repo structs can't be stored with the default serializer and raise
`Mankai::Cache::SerializationError`; see [Serializers](stores.md#serializers).

## Keys

A key can be a String, Symbol, number, boolean, `nil`, `Time` or `Date`; an object with a `cache_key`
method; or an Array or Hash of those. Arrays join with `/`:

```ruby
cache.fetch(["books", 1, :en]) { ... } # stored as "books/1/en"
```

Anything else raises `Mankai::Cache::InvalidKeyError`. Most objects' `to_s` includes a memory address,
which would never hit, so the cache rejects them instead of silently missing forever.

Give a record a `cache_key` when you want to use it as a key:

```ruby
# app/structs/book.rb
module Bookshelf
  module Structs
    class Book < Bookshelf::DB::Struct
      def cache_key = "books/#{id}"
    end
  end
end
```

## Versions

An entry written with a version is a miss when read with another version, or with none. Versions
are compared as Strings, so `version: 3` and `version: "3"` match:

```ruby
cache.write("settings", settings, version: 3)
cache.read("settings", version: 3) # => settings
cache.read("settings", version: 4) # => nil
```

An object with a `cache_version` method supplies its own version:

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
cache.fetch(book) { render_card(book) }
```

The key stays stable while the version changes, so an update invalidates the entry without deleting
it. The struct is only the key; the cached value is the String `render_card` returns.

## Expiry and stampedes

`expires_in:` and `expires_at:` set the lifetime. When a popular entry expires, many requests can miss
at once. `race_condition_ttl:` lets the first caller write the expired value back for a few seconds
and recompute it while other callers get the old value:

```ruby
cache.fetch("homepage/stats", expires_in: 300, race_condition_ttl: 10) do
  expensive_stats
end
```

## Multiple keys and counters

```ruby
cache.write_multi({"a" => 1, "b" => 2})
cache.read_multi("a", "b", "c")              # => {"a" => 1, "b" => 2}
cache.fetch_multi("a", "b", "c") { |key| compute(key) } # computes only "c"
cache.delete_multi(["a", "b"])               # => 2

cache.increment("signups")                   # => 1, atomically
cache.decrement("signups", 1)                # => 0
```

`increment` and `decrement` depend on the store. The SQL store locks the row, so counters are safe
across processes. The memory store is per process.

`cache.clear` deletes every entry in the store, including entries written under other namespaces.

## Cache a view fragment

Hanami generates `app/views/helpers.rb` and `app/views/context.rb`. Add the helper to the first and
the cache to the second:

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

Then wrap the fragment:

```erb
<% books.each do |book| %>
  <%= cache ["v1", book] do %>
    <%= render "books/card", book: book %>
  <% end %>
<% end %>
```

The helper takes the same options as `fetch` and stores entries under `views/`. Every part of the
key must be a valid [key](#keys): `book` here needs a `cache_key` method, or the helper raises
`Mankai::Cache::InvalidKeyError`. Without one, use its id and update time:

```erb
<%= cache ["v1", "books", book.id, book.updated_at] do %>
```

The key must change whenever the HTML should:

- Include the records the fragment shows and their versions.
- Include the locale, role or anything else the HTML depends on.
- Bump a version in the key when you change the template.

Template changes aren't tracked automatically.

## Invalidate

Pick the cheapest invalidation that is correct:

| Pattern | Use it when |
|---|---|
| Delete the key after a write | The write is rare and the key is known. |
| Put `updated_at` or `cache_version` in the key | The record changes often and the key is easy to derive. |
| Use a version in a fragment key | The template changed and old HTML is still valid to drop. |
| Let it expire | A short staleness window is acceptable. |

```ruby
cache.delete(["books", id])
```

## Events

The cache publishes events on the app's `"notifications"` bus. Event names are Symbols, such as
`:"mankai.cache.fetch"`:

| Event | Payload |
|---|---|
| `read`, `fetch` | `key:`, `hit:` |
| `read_multi` | `keys:`, `hits:` (the keys that hit) |
| `write`, `delete` | `key:` |
| `write_multi`, `delete_multi` | `keys:` |
| `increment` | `key:`, `amount:` (negative for `decrement`) |
| `clear`, `cleanup` | |

Keys are the stored strings, after namespacing. Every event also has `time:` in milliseconds, and
`exception:` when the operation raised.

The events are registered when the cache provider starts, and subscribing before that raises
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

Read optional keys from `event.payload`: `event[:name]` raises `KeyError` when the payload lacks it.

## Next

- [Stores and serialization](stores.md): choose a store and serializer.
- [Testing the cache](testing.md): test stores and cache behaviour.
- [Cache reference](../../cache/index.md): every method and option.
