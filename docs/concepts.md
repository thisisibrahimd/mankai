# Core concepts

Mankai adds three tools to a Hanami app: background jobs, a cache, and websockets. Each tool solves
a different problem, and each works on its own. This page explains what they do and when to reach
for one. You don't need experience with Rails, Active Job, Action Cable, or the Rails cache.

## How a Hanami request works

A Hanami app handles a request in one process, from an action to a response:

```text
browser ──request──► action ──► repository, mailer, external API ──► response ──► browser
```

Everything inside the action must finish before the browser gets a response. Work that takes a long
time, waits on another service, or fails often makes the request slow or unreliable. The three Mankai
tools move or share work outside that single request.

## Background jobs

A background job is a unit of work you ask the app to run later, outside the request that triggered
it. The request stores a small record and returns. A separate process picks up the record and runs
the job.

```text
request ──► enqueuer ──► backend (stores the job) ──► worker ──► job#call
```

The words you'll see:

- **Job**: a class with a `#call` method. In Hanami, a job is a component under `app/jobs/`, registered
  as `jobs.<name>`.
- **Enqueue**: store a request to run a job later. Enqueuing returns a `Result`: `Success` with the
  stored job, or `Failure` for an unknown job, invalid arguments or a backend error. Exceptions
  raised by your own enqueue callbacks or middleware still propagate.
- **Backend**: where pending jobs live. `:memory` is for tests, `:inline` runs immediately,
  `:async` runs on threads in the same process, and the SQL backend persists jobs for worker
  processes.
- **Queue**: a named list inside a backend, such as `"default"` or `"mailers"`. Workers choose which
  queues to serve.
- **Worker**: a process that claims jobs from a queue and runs them.
- **Retry**: run a failed job again, usually with a delay. Retries are off by default: a job runs
  once unless you raise `config.max_attempts` or declare `retry_on` rules on the job class.
- **Idempotent**: safe to run more than once. The SQL backend delivers at least once, so a job can
  run again after a crash.

In Hanami, you inject `queue.enqueuer` and call it with the job's container key and a hash of
arguments:

```ruby
include Deps["queue.enqueuer"]

enqueuer.call("jobs.send_welcome", {user_id: 1})
```

Use a job when the work doesn't need to finish before the response: sending email, importing a file,
calling a slow API, or rebuilding a report. Don't use a job when the response needs the result, such
as validating input or loading the record the page renders.

Jobs and caching are independent. A job can write to the cache, and a cached action can enqueue a
job, but neither gem requires the other.

## Cache

A cache stores the result of expensive work under a key. The next request checks the key first. If
the key exists, the cache returns the stored value without running the work again. That is a **hit**.
If the key is missing or expired, the cache runs the block, stores the result, and returns it. That
is a **miss**.

```text
fetch(key) ──► key exists? ──yes──► return stored value
                    │
                    no
                    ▼
              run the block ──► store the value ──► return it
```

The words you'll see:

- **Key**: identifies an entry. `["books", 1]` becomes `"books/1"`.
- **Value**: the stored Ruby object. The default serializer is `:marshal`; `:json` stores plain data.
- **Expiration (TTL)**: how long an entry stays valid, set with `expires_in:` or `expires_at:`.
- **Invalidation**: removing or bypassing an entry when the data changes.
- **Store**: where entries live. Memory is per process, file is per machine, and SQL is shared
  between processes and servers.

In Hanami, you inject the `cache` component:

```ruby
include Deps["cache", "repos.book_repo"]

book = cache.fetch(["books", id], expires_in: 600) { book_repo.find(id)&.to_h }
```

Cache plain data such as hashes, strings and numbers. Repository structs can't be serialized, so
convert them with `to_h` first.

Views can cache a fragment with the `cache` helper. HTTP caching (`cache_control`, `expires`,
`fresh`) stays in Hanami itself; Mankai caches the work that produces data or HTML.

Use a cache when the same expensive result is requested repeatedly and a slightly old value is
acceptable. Don't cache data that must be exact on every request, and don't put one user's private
output in a shared key.

## Websockets

A websocket is a long-lived connection between the browser and the server. Unlike a normal HTTP
request, either side can send a message at any time. The server can push a change to every
subscriber without the browser polling.

```text
browser ──connect──► endpoint ──► channel ──► stream
                                      │
server ──broadcast(stream, data) ─────┘──► every subscribed browser
```

The words you'll see:

- **Endpoint**: the Rack app you mount in `config/routes.rb`. It runs in the app's middleware stack,
  so the session and security middleware you've enabled apply.
- **Channel**: a component that decides whether a connection may subscribe and what to do with
  messages. It's stateless; keep business logic in an operation or job.
- **Subscription**: one connection's membership in a channel, with validated params.
- **Stream**: a named destination such as `Stream.of("chat", 42)`. Broadcasts go to a stream.
- **Broadcast**: send a JSON message to every subscriber of a stream.
- **Identity**: who the connection belongs to, returned by the authenticator. You configure an
  authenticator that reads the session or a signed token; anonymous connections are only allowed
  when you turn them on.

In Hanami, the endpoint is mounted in routes and channels live under `app/channels/`. Channels
aren't discovered: the provider lists each one a browser may reach in `config.channels`, next to
the backend, authenticator and allowed origins:

```ruby
mount Hanami.app["sockets.endpoint"], at: "/sockets"
```

Use websockets when the server must push updates with low latency: chat, notifications, live
dashboards, collaborative editing. Don't use them when a periodic request is enough. They add a
long-lived connection, an authenticator, and origin checks to operate.

## Which tool do I need?

Use this table to match the problem to the tool:

| Problem | Tool |
|---|---|
| The request waits on email, a file, or a slow API | Background job |
| The same expensive query or page part is rebuilt on every request | Cache |
| The browser must see a change without asking for it | Websocket |
| The response needs the result immediately | None of these; do the work in the action |
| The data must be exact on every read | None of these; read the source |
| Updates every few minutes are enough | Polling, not a websocket |

## Glossary

The docs use these terms:

| Term | Meaning |
|---|---|
| Backend | Storage and runtime for pending jobs, or for websocket broadcasts |
| Broadcast | Send a websocket message to every subscriber of a stream |
| Cache hit / miss | The key exists / the key is missing or expired |
| Channel | A websocket component that accepts subscriptions and handles messages |
| Enqueue | Store a job to run later |
| Idempotent | Safe to run more than once with the same result |
| Queue | A named list of jobs inside a backend |
| Result | A success or failure value returned by enqueuing, instead of an exception |
| Store | Where cache entries live |
| Stream | A named websocket destination |
| Worker | A process that claims and runs jobs |

## Next steps

- [Install Mankai](get-started/installation.md).
- [Run your first background job](tutorials/first-job.md).
- [Cache your first page fragment](tutorials/first-cache.md).
- [Add your first websocket channel](tutorials/first-websocket.md).
- Go deeper: [jobs](guides/jobs/overview.md), [cache](guides/cache/overview.md) and
  [sockets](guides/sockets/overview.md) guides.
- Read [Principles](principles.md) for the design rules behind the gems.
