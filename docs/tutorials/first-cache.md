# Cache your first page fragment

In this tutorial, you add a cache to a Hanami app, cache part of a page, and confirm that the second
request reuses the stored HTML. Then you cache data in an action. You don't need experience with
cache libraries. Allow about 10 minutes.

You'll use the file store, so entries survive code reloads in development. If you only want to try
the cache, the memory store works with no setup.

## Before you begin

You need a Hanami 3 app that boots with `bin/dev`.

Run all commands from the app root. The examples use `Bookshelf` as the app module; replace it with
your app's module. The [demo app](https://github.com/thisisibrahimd/mankai/tree/main/examples/demo_app)
has the finished clock page (`/clock`).

## Step 1: Add the gem

Add the cache gem to your `Gemfile`:

```ruby
# Gemfile
gem "mankai-cache"
```

Install the bundle:

```bash
bundle install
```

You don't need a database for this tutorial. The file store writes under `tmp/cache`.

## Step 2: Register the cache provider

Create `config/providers/cache.rb`:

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

This registers the `"cache"` component. Development and production use the file store, with a
default lifetime of one hour. Tests use the memory store, which starts empty in each test run; see
[Testing the cache](../guides/cache/testing.md) for clearing it between examples.

## Step 3: Give views the cache

Hanami generated `app/views/helpers.rb` and `app/views/context.rb` with your app. Add the cache
helper to the first:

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

And the cache to the view context, where the helper looks for it:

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

## Step 4: Add a page

Generate an action, with its view, template and route:

```bash
bundle exec hanami generate action clock.show --url=/clock
```

This creates `app/actions/clock/show.rb`, `app/views/clock/show.rb`,
`app/templates/clock/show.html.erb`, and adds `get "/clock", to: "clock.show"` to
`config/routes.rb`.

Expose a value that changes on every request:

```ruby
# app/views/clock/show.rb
module Bookshelf
  module Views
    module Clock
      class Show < Bookshelf::View
        expose(:rendered_at) { Time.now.utc.strftime("%H:%M:%S.%L") }
      end
    end
  end
end
```

## Step 5: Cache a page fragment

Wrap part of the template in the `cache` helper:

```erb
<%# app/templates/clock/show.html.erb %>
<h1>Clock</h1>

<%= cache "clock", expires_in: 60 do %>
  <p>Cached at <%= rendered_at %></p>
<% end %>

<p>Rendered at <%= rendered_at %></p>
```

The cached time stays the same for a minute while the rendered time changes on every request.

The key must change whenever the HTML should change. Include the records the fragment shows and
their versions, plus anything else it depends on, such as the locale. Template changes aren't
tracked, so bump a version in the key when you edit the markup:

```erb
<%= cache ["v2", "clock"], expires_in: 60 do %>
```

## Step 6: Confirm a hit

Start the app with `bin/dev` and open `/clock`:

1. Load the page. The cached and rendered times match.
2. Reload within a minute. The cached time stays the same; the rendered time changes.
3. Wait for the entry to expire, then reload. Both times match again.

## Step 7: Cache data in an action

The cache isn't only for HTML. Inject it anywhere with `Deps` and wrap the expensive part in
`fetch`. With a books repo, an action can cache a book:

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
            Hanami.app["logger"].info("Loading book #{id}")
            book_repo.find(id)&.to_h
          end
        end
      end
    end
  end
end
```

`cache.fetch` runs the block only on a miss. The array key `["books", id]` is stored as
`"books/<id>"`, and the entry expires after 10 minutes. The log line appears on the first request
only, until the entry expires or you delete it.

The block returns `to_h`, a Hash, not the struct the repo returns. The cache stores a serialized
copy, and the default serializer can't store ROM structs: writing one raises
`Mankai::Cache::SerializationError`. In the template, read the book's fields as `book[:title]`.

## Step 8: Invalidate an entry

Delete an entry when the data changes:

```ruby
cache.delete(["books", id])
```

Or change the key so the old entry is no longer read. A record's `updated_at` in the key is a simple
version:

```ruby
cache.fetch(["books", book.id, book.updated_at.to_i]) { render_card(book) }
```

Objects with `cache_key` and `cache_version` methods can supply both themselves. See
[Versions](../cache/index.md#versions).

## Step 9: Share the cache between processes

The file store works on one machine. When several processes or servers must share entries, install
`mankai-cache-sql`:

```ruby
# Gemfile
gem "mankai-cache"
gem "mankai-cache-sql"
```

Create the table and migrate:

```bash
bundle exec ruby -e 'require "mankai/cache/sql"; Mankai::Cache::SQL::Migration.install(root: ".")'
bundle exec hanami db migrate
```

Point the provider at the SQL store:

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

The SQL store uses the app's database (`DATABASE_URL`). It deletes old entries in the background,
so you don't need a separate cleanup job; `max_age: 7 * 86_400` deletes entries a week after they
were written, even if their `expires_in` is longer.

## Before you cache in production

- Don't put one user's private output in a shared key. Include the user or role in the key, or don't
  cache that fragment.
- The default `:marshal` serializer can load arbitrary Ruby objects. Keep the store private to the
  app. Use `:json` if the store is shared with anything you don't control.
- A cache miss must still produce a correct result.
- HTTP caching is separate. Hanami responses already have `cache_control`, `expires` and `fresh`;
  use them for whole responses.

## What's next

- Read the [cache guide](../guides/cache/overview.md) for the full model and store
  trade-offs.
- Read [Reading and writing](../cache/index.md#reading-and-writing) for `fetch_multi`, counters and
  expiry options.
- Read [Stores](../cache/index.md#stores) to choose memory, file or SQL.
- Read [Serializers](../cache/index.md#serializers) before caching anything but plain data.
- Read the full [cache reference](../cache/index.md).
