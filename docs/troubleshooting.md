# Troubleshooting

Find the error or symptom you see, then apply the fix. Each section links to the page that explains
the behaviour.

## Installing

**`hanami jobs` or `hanami sockets` is not a command.**
The gem isn't in the `:cli` group. Use `group: [:default, :cli]` in the `Gemfile`, then
`bundle install`.

**`hanami sockets install --backend=sql` prints "Add mankai-sockets-sql to your Gemfile" and writes no
migration.**
`mankai-sockets-sql` isn't in the `:cli` group. The `hanami` command loads only that group.

**`hanami jobs install` says the SQL backend needs no installation.**
`mankai-jobs-sql` isn't in the `:cli` group.

**`Dry::Core::Container::KeyError` for `queue.enqueuer`, `cache` or `sockets.endpoint`.**
The provider isn't loaded. Check the file is in `config/providers/`, the provider name, and the
`require` lines at the top. Jobs components use the provider's name: `queue.enqueuer` comes from
`register_provider(:queue, ...)`.

**A boot warning about `fractional_seconds`, a busy handler or the pool size.**
See [Prepare the database](get-started/installation.md#prepare-the-database).

## Jobs

**Jobs are enqueued but never run.**
With the SQL backend, jobs run only in `hanami jobs start`. Add `worker: bundle exec hanami jobs start`
to `Procfile.dev`. Check that the worker serves the job's queue: mailer jobs use `mailers`.

**`hanami jobs start` raises `UnsupportedError`, "has no worker processes".**
The provider uses `:memory`, `:inline` or `:async`. Those backends run jobs inside the process that
enqueued them. Use the SQL backend for a worker.

**A job fails once and isn't retried.**
Retries are off by default (`config.max_attempts` is 1). Raise `max_attempts` or add `retry_on`
rules. `retry_later` also counts against `max_attempts`. See
[Reliability and operations](guides/jobs/reliability-and-operations.md).

**An argument is missing inside `#call`.**
A job with a `contract` keeps only the keys the contract declares. Declare every argument, using
`optional` for optional ones.

**`Dry::Events::InvalidSubscriberError` when subscribing to `mankai.jobs.*` events.**
Subscribe after the queue provider has started, in its `after(:start)` block. See
[Events](jobs/index.md#events).

**Jobs show as failed with `ProcessPrunedError` or `ProcessExitError`.**
The worker process stopped or disappeared while running them. These jobs skip retry rules; retry
them with `Hanami.app["queue.backend"].retry_failed(ids)`.

## Cache

**`Mankai::Cache::SerializationError` when caching a repository result.**
Repository structs can't be serialized. Cache plain data instead, such as `book_repo.find(id)&.to_h`.

**The block runs on every call.**
The test environment may use the `:null` store, which never keeps a value; use `:memory`. Also
check that the key and `version:` are the same on each call.

**`Mankai::Cache::InvalidKeyError` from the view helper.**
An object in the key has no `cache_key`. Add `cache_key` to the struct or part, or build the key
from plain values: `cache ["v1", "books", book.id, book.updated_at]`.

**`Dry::Events::InvalidSubscriberError` when subscribing to `mankai.cache.*` events.**
Use Symbol event names (`:"mankai.cache.fetch"`) and subscribe in the cache provider's
`after(:start)` block.

## Websockets

**`ConfigurationError`: channel key "channels.chat" ... is not registered.**
No component matches the key. Check that `app/channels/chat.rb` defines
`Bookshelf::Channels::Chat`.

**`ConfigurationError`: config.authenticator is required unless config.allow_anonymous is true.**
Set an authenticator, or `config.allow_anonymous = true` while developing.

**The browser can't load `mankai-sockets.js` (404).**
Hanami doesn't serve `public/` on its own. Import the client through hanami-assets, or serve
`public/js` with `Rack::Static`. See
[Loading the client](sockets/index.md#loading-the-client).

**The handshake fails before the socket opens.**
Check the HTTP status in the browser's network tab:

| Status | Cause |
|---|---|
| 403 | The page's origin isn't in `allowed_origins`. Behind a proxy, check `X-Forwarded-Proto` and `Host`. |
| 426 | The request wasn't a websocket upgrade. Check the URL and the proxy's upgrade headers. |
| 400 | The client didn't offer the `mankai.sockets.v1` subprotocol. Use the Mankai client. |
| 501 | The server doesn't support Rack full hijack. Use Puma. |

**The connection opens, then closes with 4401 and doesn't reconnect.**
Authentication failed. The authenticator returned `nil`, the session has no user (are sessions
enabled?), or the token is invalid, expired, or sent to an app without `token_secret`.

**A broadcast from the console or a job never reaches the browser.**
The `:memory` backend only reaches browsers connected to the same process. Use
`mankai-sockets-sql`.

**`perform` rejects with "not connected".**
Call it after the consumer's `connected` callback fires.

The full list of close codes is in
[PROTOCOL.md](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-sockets/PROTOCOL.md#close-codes).
