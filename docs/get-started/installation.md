# Install Mankai

This page helps you choose the Mankai gems your Hanami app needs, install them, and check that they
load. If you're new to background jobs, caching or websockets, read [Core concepts](../concepts.md)
first. After installing, follow the tutorial for the feature you need.

Mankai is a set of independent gems. Install only the ones that solve a problem you have. A jobs
gem doesn't install a cache, and a cache gem doesn't install websockets.

## Before you begin

You need:

- Ruby 3.3 or later.
- A Hanami 3 app that boots with `bin/dev` and `bundle exec hanami console`. Hanami 3.1 or later
  adds code reloading in job workers. See [Compatibility](../compatibility.md).
- For the SQL gems, Hanami's database layer (`hanami-db`) set up with `DATABASE_URL`: PostgreSQL,
  MySQL, MariaDB or SQLite.
- For websockets, Puma or another server that supports Rack full hijack.

The core gems work without a database.

## Choose your gems

| Gem | Adds | Use it when |
|---|---|---|
| `mankai-jobs` | Background jobs with memory, inline and async backends | You're writing tests, or jobs can run on threads inside the web process |
| `mankai-jobs-sql` | A SQL backend plus worker, dispatcher, scheduler and supervisor processes | Jobs must survive a restart, run in a separate worker process, or run on a schedule |
| `mankai-cache` | A cache component with memory, file and null stores | You want to reuse an expensive result, or cache part of a page |
| `mankai-cache-sql` | A SQL store | Several processes or servers must share cached entries |
| `mankai-sockets` | A websocket endpoint, channels and a browser client, with a memory backend | The server must push messages to the browser |
| `mankai-sockets-sql` | A SQL broadcast backend | Broadcasts must cross processes, such as from a job worker or the console |

Start with the core gem. Add the SQL gem for the same feature when you need shared state or
separate processes, which most production apps do.

## Add the gems

Add the gems you need to your `Gemfile`:

```ruby
# Jobs
gem "mankai-jobs", group: [:default, :cli]
gem "mankai-jobs-sql", group: [:default, :cli]

# Cache
gem "mankai-cache"
gem "mankai-cache-sql"

# Websockets
gem "mankai-sockets", group: [:default, :cli]
gem "mankai-sockets-sql", group: [:default, :cli]
```

The `hanami` command loads only the gems in the `:cli` group. Keep the jobs and sockets gems in
`[:default, :cli]`: without `:cli`, `hanami jobs ...` and `hanami sockets ...` don't exist, and the
installers can't see the SQL gems, so they write no migrations. The command code itself only loads
inside `hanami` commands, never in your web processes.

Install the bundle:

```bash
bundle install
```

## Prepare the database

Skip this section if you installed only core gems.

The SQL gems use the app's default database gateway (`"db.gateway"`), so the app needs `hanami-db`
and a `DATABASE_URL`. Check your database's settings before you run any migration:

- **MySQL and MariaDB:** add `fractional_seconds=true` to `DATABASE_URL`, for example
  `mysql2://localhost/bookshelf?fractional_seconds=true`. Without it, times are stored in whole
  seconds.
- **SQLite:** give the connection a busy handler, so a thread waiting for a lock doesn't stop every
  other thread in the process:

    ```ruby
    # config/providers/db.rb
    Hanami.app.configure_provider :db do
      config.gateway :default do |gw|
        gw.connection_options after_connect: ->(conn) { conn.busy_handler_timeout = 5000 }
      end
    end
    ```

- **Connection pool:** a jobs worker needs its thread count plus 2 connections, and the sockets SQL
  backend needs its executor threads plus 1. Raise `max_connections` on the URL if the gems log a
  pool warning at boot.

The gems never change your connection settings. They log a warning at boot that says what to fix.

Then install the tables for the SQL gems you added, and migrate:

```bash
bundle exec hanami jobs install
bundle exec ruby -e 'require "mankai/cache/sql"; Mankai::Cache::SQL::Migration.install(root: ".")'
bundle exec hanami sockets install --backend=sql
bundle exec hanami db migrate
```

`hanami sockets install` also copies the browser client into your app. Use `--backend=memory` to
copy the client without writing a migration.

The migrations are idempotent, so running an installer or a migration twice does no harm. The
migration files belong to your app, and you can edit them. After upgrading the jobs gems, run
`hanami jobs install` again: it adds only the migrations you don't have.

## Register providers

Each core gem registers its components through a Hanami provider. The SQL gems plug into those
providers as a backend or store. Create a provider file for each feature you installed.

### Jobs

```ruby
# app/job.rb
# auto_register: false
require "mankai/jobs"

module Bookshelf
  class Job < Mankai::Jobs::Job
  end
end
```

```ruby
# config/providers/queue.rb
require "mankai/jobs"
require "mankai/jobs/sql"

Hanami.app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure do |config|
    config.backend = Hanami.env?(:test) ? :memory : Mankai::Jobs::SQL.backend
  end
end
```

Name the provider `queue`, not `jobs`. Your job classes are already registered under `jobs.`, so
`queue.enqueuer` and `queue.backend` can't clash with them.

With the SQL backend, jobs run only while a worker runs. Add one to `Procfile.dev`, so `bin/dev`
starts it next to the web server:

```text
web: bundle exec hanami server
worker: bundle exec hanami jobs start
```

In production, run `bundle exec hanami jobs start` as its own process. See
[Deploy to production](../deploying.md).

### Cache

```ruby
# config/providers/cache.rb
require "mankai/cache"
require "mankai/cache/sql"

Hanami.app.register_provider(:cache, from: :mankai_cache) do
  configure do |config|
    config.store = Hanami.env?(:test) ? :memory : Mankai::Cache::SQL.store
    config.expires_in = 3600
  end
end
```

Without `mankai-cache-sql`, drop its `require` and use `:file`, which keeps entries in `tmp/cache`
on one machine. The cache needs no extra process.

### Websockets

Sockets need a few more pieces than the other gems: a channel, a route, and a way to know who is
connecting. Start with a base class and one channel, because the provider checks at boot that every
channel it lists exists:

```ruby
# app/channel.rb
# auto_register: false
require "mankai/sockets"

module Bookshelf
  class Channel < Mankai::Sockets::Channel
  end
end
```

```ruby
# app/channels/chat.rb
module Bookshelf
  module Channels
    class Chat < Bookshelf::Channel
      def subscribe(_subscription)
        Success(streams: [Mankai::Sockets::Stream.of("chat")])
      end
    end
  end
end
```

```ruby
# config/providers/sockets.rb
require "mankai/sockets"
require "mankai/sockets/sql"

Hanami.app.register_provider(:sockets, namespace: true, from: :mankai_sockets, source: :sockets) do
  configure do |config|
    config.backend = Hanami.env?(:test) ? :memory : Mankai::Sockets::SQL.backend
    config.allow_anonymous = true # development only: replace with an authenticator
    config.allowed_origins = :same_origin
    config.channels = {"chat" => "channels.chat"}
  end
end
```

```ruby
# config/routes.rb
mount Hanami.app["sockets.endpoint"], at: "/sockets"
```

`allow_anonymous` lets anyone connect, which is fine while you try things out. Before you deploy,
replace it with an authenticator that reads the session or a token. The
[websocket tutorial](../tutorials/first-websocket.md) and
[Authentication and the browser](../guides/sockets/authentication.md) show both, along with loading
the browser client on a page.

## Verify the install

Boot the app:

```bash
bundle exec hanami console
```

Check that each installed component resolves:

```ruby
Hanami.app["queue.enqueuer"]   # jobs
Hanami.app["cache"]            # cache
Hanami.app["sockets.endpoint"] # websockets
```

If something goes wrong:

- `Dry::Core::Container::KeyError`: the provider isn't loaded. Check the provider file's name and
  location, and the `require` at the top.
- `Mankai::Sockets::ConfigurationError` "channel key ... is not registered": a key in
  `config.channels` has no matching class. Check the file path and the module names.
- `Mankai::Sockets::ConfigurationError` about the authenticator: set `config.authenticator`, or
  `config.allow_anonymous = true` in development.

More errors and fixes are in [Troubleshooting](../troubleshooting.md).

## Next steps

- Follow [Run your first background job](../tutorials/first-job.md).
- Follow [Cache your first page fragment](../tutorials/first-cache.md).
- Follow [Add your first websocket channel](../tutorials/first-websocket.md).
- Use the gem references for every setting and API: [Jobs](../jobs/index.md),
  [Cache](../cache/index.md), [Sockets](../sockets/index.md).
