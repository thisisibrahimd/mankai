# Testing the cache

Caching is easy to test because the cache is a component and the store is interchangeable. This page
covers the test setup, assertions and store tests.

## Use the memory store and clear it

Use the memory store in tests, and clear it before each example:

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
# spec/support/cache.rb
RSpec.configure do |config|
  config.before { Hanami.app["cache"].clear }
end
```

The memory store keeps values, so a test can check that a value was stored and reused. It is per
process and starts empty, and `clear` stops one example from reading another's entries.

Use the `:null` store instead only if no test depends on a value being kept: with it, `fetch` runs
its block every time.

## Test cache behaviour

Resolve the cache and exercise it directly:

```ruby
# spec/cache_spec.rb
RSpec.describe "book caching" do
  subject(:cache) { Hanami.app["cache"] }

  it "runs the block on a miss and reuses the value on a hit" do
    calls = 0
    compute = ->(_key) { calls += 1; "value" }

    expect(cache.fetch("key", expires_in: 60, &compute)).to eq("value")
    expect(cache.fetch("key", expires_in: 60, &compute)).to eq("value")
    expect(calls).to eq(1)
  end

  it "recomputes after delete" do
    cache.write("key", "value")
    cache.delete("key")
    expect(cache.fetch("key") { "new" }).to eq("new")
  end
end
```

## Test expiry without sleeping

The cache reads the time from a clock. To control time in a test, build a cache with a clock you can
move, and pass it to the object under test. Hanami components take their dependencies as keyword
arguments, so this replaces the app's cache for that one object:

```ruby
# app/book_stats.rb
module Bookshelf
  class BookStats
    include Deps["cache", "repos.book_repo"]

    def count
      cache.fetch("books/count", expires_in: 300) { book_repo.count }
    end
  end
end
```

```ruby
# spec/book_stats_spec.rb
RSpec.describe Bookshelf::BookStats do
  subject(:stats) { described_class.new(cache: cache, book_repo: book_repo) }

  let(:clock) { Struct.new(:now) { def call = now }.new(Time.utc(2026, 1, 1, 12)) }
  let(:cache) { Mankai::Cache.new(clock: clock) }
  let(:book_repo) { double(:book_repo, count: 3) }

  it "counts again after five minutes" do
    expect(stats.count).to eq(3)

    allow(book_repo).to receive(:count).and_return(4)
    expect(stats.count).to eq(3)

    clock.now += 300
    expect(stats.count).to eq(4)
  end
end
```

`Mankai::Cache.new` uses a memory store by default. The clock is any object whose `call` returns a
`Time`; the example moves this one forward with `clock.now += 300`.

## Test an action that caches

Use a request spec and assert the observable result. To check that a value was cached, look in the
cache after the request:

```ruby
# spec/requests/books_spec.rb
RSpec.describe "GET /books/:id", type: :request do
  it "caches the book" do
    get "/books/1"

    expect(last_response).to be_ok
    expect(Hanami.app["cache"].exist?(["books", "1"])).to be(true)
  end
end
```

The request and the spec share the one `"cache"` component, so this works with the memory store.
Route params are Strings, so the key the action builds is `["books", "1"]`.

## Test the view helper

Render the page twice and compare the cached part. This spec, from the demo app, checks that a
fragment cached for a minute keeps its time while the rest of the page changes:

```erb
<%# app/templates/clock/show.html.erb %>
<%= cache "clock", expires_in: 60 do %>
  <p>Cached at <%= rendered_at %></p>
<% end %>
<p>Rendered at <%= rendered_at %></p>
```

```ruby
# spec/requests/clock_spec.rb
RSpec.describe "Clock", type: :request do
  it "caches part of the page" do
    get "/clock"
    cached = last_response.body[/Cached at ([\d:.]+)/, 1]

    sleep 0.01
    get "/clock"
    expect(last_response.body[/Cached at ([\d:.]+)/, 1]).to eq(cached)
    expect(last_response.body[/Rendered at ([\d:.]+)/, 1]).not_to eq(cached)
  end
end
```

## Test a store

Adapter authors can use the shared examples:

```ruby
require "mankai/cache/testing/store_examples"

RSpec.describe MyStore do
  subject(:store) { MyStore.new }

  it_behaves_like "a mankai-cache store"
end
```

The examples cover reads, writes, deletes, multi-key operations, expiry and cleanup.

## Next

- [Cache data and views](usage.md): the API and invalidation patterns.
- [Stores and serialization](stores.md): the store interface.
- [Cache SQL](../sql/cache.md): test against the shared SQL store.
- [Cache reference](../../cache/index.md): every setting and method.
