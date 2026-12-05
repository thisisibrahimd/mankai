# Compatibility

This page lists what Mankai supports and what CI actually tests. "Tested" means the gem's full
suite runs against that version.

## Ruby

All six gems require Ruby 3.3 or later. CI runs every suite on Ruby 4.0 and 3.4.

## Hanami

Mankai targets Hanami 3. The demo app runs on Hanami 3.0, and CI runs its specs.

| Feature | Needs |
|---|---|
| Providers, `Deps`, slices, the `hanami jobs` and `hanami sockets` commands | Hanami 3.0+ |
| Code reloading in `hanami jobs start` workers | Hanami 3.1+ |
| The development error page that offers to install missing jobs tables | Hanami 3.1+ |

Hanami 2 isn't tested. The gems don't depend on the `hanami` gem directly, so Bundler won't stop
you from installing them on Hanami 2.

## Databases

The SQL gems use Sequel through `hanami-db`. CI runs all three SQL suites against these servers:

| Database | Tested versions | Notes |
|---|---|---|
| PostgreSQL | 16, 17, 18, 19 | |
| MySQL | 9.7, 26.10 | Add `fractional_seconds=true` to the URL |
| MariaDB | 12.3, 13.1 | Add `fractional_seconds=true` to the URL |
| SQLite | 3 | Add a busy handler; writes are serialized, which suits small apps |

The jobs backend claims jobs with `FOR UPDATE SKIP LOCKED`, which PostgreSQL 9.5+, MySQL 8+ and
MariaDB 10.6+ support. Older versions of those servers within that range should work, but CI
doesn't run them.

## Web servers

Websockets need a Rack 3 server with full hijack. Puma supports it and is what the demo app and the
docs use. Jobs and the cache work with any Rack server.

## Browsers

The browser client is a dependency-free ES module. It needs a browser with native `WebSocket` and
ES module support, which every current browser has.
