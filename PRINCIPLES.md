<p align="center">
  <img src="https://raw.githubusercontent.com/thisisibrahimd/mankai/main/assets/logo/mankai-logo.svg" alt="Mankai" width="72">
</p>

# Principles

Mankai's gems plug into [Hanami](https://hanamirb.org) apps, so they follow the principles Hanami and the
[dry-rb](https://dry-rb.org) libraries are built on. This page writes those principles down, says what each
one means for Mankai's code, and ends with a checklist for reviewing changes.

These are our reading of Hanami's guides and of how Hanami, dry-rb and ROM are written. They are not an
official statement from the Hanami team.

## Contents

1. [Explicit over implicit](#1-explicit-over-implicit)
2. [Dependency injection through the container](#2-dependency-injection-through-the-container)
3. [Small, stateless, thread-safe components](#3-small-stateless-thread-safe-components)
4. [Value objects for data](#4-value-objects-for-data)
5. [Results as values](#5-results-as-values)
6. [Separation of layers](#6-separation-of-layers)
7. [Slices as boundaries](#7-slices-as-boundaries)
8. [Settings from the environment](#8-settings-from-the-environment)
9. [Cheap, lazy boot](#9-cheap-lazy-boot)
10. [Code reloading in development](#10-code-reloading-in-development)
11. [Rack and middleware](#11-rack-and-middleware)
12. [Works without Hanami](#12-works-without-hanami)
13. [Observability through notifications](#13-observability-through-notifications)
14. [No monkey patching](#14-no-monkey-patching)
15. [A clear public API, carefully versioned](#15-a-clear-public-api-carefully-versioned)
16. [Testable in isolation](#16-testable-in-isolation)
17. [Secure by default](#17-secure-by-default)
18. [Small, focused gems](#18-small-focused-gems)

---

## 1. Explicit over implicit

**Nothing happens unless the app's code says so.** A reader should be able to find, by reading the app,
everything that runs and why.

- No lookups from naming conventions that a reader cannot see. The names clients or config use are listed
  where they are used, like routes.
- No methods called because of their names, and never a method chosen from incoming data
  (`public_send(params[:action])`).
- No globals (`Mankai.cache`, `Mankai::Jobs.enqueue`); everything is reached through the container.
- No defaults that quietly change security. Settings such as allowed origins are required, and opting out
  is written down.
- Where a default exists, the docs show it written out.

Hanami does use one convention: a component's container key comes from its file path
(`app/repos/book_repo.rb` → `"repos.book_repo"`). That is uniform and documented, so it is not hidden
behaviour. What we avoid is convention deciding *what can be reached from outside* or *what runs*.

```ruby
# Explicit: the channels clients may subscribe to are listed.
config.channels = {"chat" => "channels.chat"}

# Not: any class under app/channels/ becomes reachable because of its name.
```

**In Mankai:** job keys are explicit strings (`enqueuer.call("jobs.import", ...)`); the cache needs keys that
can be turned into strings and raises `InvalidKeyError` instead of falling back to `to_s`; the SQLite fix is
logged as a warning for the app to apply, not done to the app's connection behind its back.

## 2. Dependency injection through the container

**Objects get their collaborators through `Deps[...]`, never by reaching for them.**

```ruby
class Books::Show < Hanami::Action
  include Deps["cache", "repos.book_repo"]
end
```

- Every Mankai service is a container component: `"cache"`, `"queue.enqueuer"`, `"sockets.broadcaster"`.
- No class-level state, singletons or `@@variables`; no `Mankai::Something.instance`.
- Gems register components through **provider sources** (`register_provider(:cache, from: :mankai_cache)`),
  so the app decides the name, the configuration and when it starts.
- Optional collaborators (`"logger"`, `"notifications"`) are looked up by container key, set in the
  provider's settings.

## 3. Small, stateless, thread-safe components

**A component is built once and shared by every thread, so it holds no state for any one request.**

- Hanami apps run threaded (Puma), so a component's instance variables must not change after it is built.
- Per-request or per-connection state lives in objects passed in: a `Subscription`, an `Envelope`, a request.
- Each component does one job, ideally behind one method (`#call`).
- Where state must be shared (a connection table, a memory store), it is guarded by a `Mutex` or `Monitor`
  and kept in one place.

```ruby
# Stateless: everything about this connection arrives as an argument.
def receive(subscription, message)
  ...
end
```

## 4. Value objects for data

**Data travels as small, immutable value objects, not as hashes passed around or objects that change.**

- Use `Data.define` for records such as `Envelope`, `Outcome`, `Entry`, `Stream` and `Message`.
- Replace instead of mutate: `entry.with(expires_at: ...)`.
- Hashes are for the edges (JSON, database rows); turn them into value objects as soon as they come in.

```ruby
Entry = Data.define(:value, :expires_at, :version) do
  def expired?(now) = !expires_at.nil? && expires_at <= now
end
```

## 5. Results as values

**Expected outcomes are returned; only bugs raise.**

- Use dry-monads: `Success(value)` and `Failure(reason)`. An enqueue that a middleware refuses returns a
  `Failure`; a job that fails returns one; a channel that rejects a subscription returns one.
- Callers pattern match on the result instead of rescuing.
- Raise for programming and configuration errors (`ConfigurationError`, `InvalidKeyError`), with messages
  that say how to fix them.
- Every error class inherits from the gem's own `Error`, so apps can rescue one family.

```ruby
case enqueuer.call("jobs.import", {file: path})
in Success(envelope) then ...
in Failure(reason) then ...
end
```

## 6. Separation of layers

**Each layer has one job.** Actions handle HTTP, operations hold business logic, repos handle storage, views
render.

- Jobs and channels are thin, like actions: check their input, call an operation, return a result.
- Business rules never live inside a job, channel or provider.
- Mankai's docs and demo app show logic in operations (`Dry::Operation`) and repos, called from jobs and
  channels.

```ruby
def receive(subscription, message)
  case message.name
  when "speak" then post_message.call(room: subscription.params[:room], body: message.data["body"])
  else Failure(:unknown_action)
  end
end
```

## 7. Slices as boundaries

**A slice has its own container, components and providers.** It reaches the app only through what it
imports.

- Each slice registers its own Mankai providers; slices usually share the app's backend or store
  (`config.backend = Hanami.app["queue.backend"]`).
- Keys from slices carry the slice name (`"admin:jobs.import"`), so they never collide.
- A slice's jobs or channels can only reach that slice's components.

## 8. Settings from the environment

**Secrets and per-environment values go through `Hanami::Settings`,** which types them and reads them from
the environment.

- Never write secrets, URLs or origins into providers; read them from settings.
- Installers never edit the app's settings, providers or routes. They write migrations or copy files and
  print what to add yourself; the settings each gem needs are listed in its README.

```ruby
class Settings < Hanami::Settings
  setting :sockets_token_secret, constructor: Types::String
end
```

## 9. Cheap, lazy boot

**`prepare` loads only what is used, and a provider's `start` does no heavy work.**

- `start` builds objects. It does not start threads, open connections or run queries.
- Threads (workers, listeners, expiry) start when first needed, and again after a fork.
- Requiring a gem defines constants and registers provider sources, nothing else.
- Every provider has a `stop` that releases what `start` and later use acquired.

## 10. Code reloading in development

**On Hanami 3.1+, changed code reloads without a restart,** so long-lived objects must not hold on to app code.

- Look components up in the container when they are needed (each job run, each socket message), not once
  at boot.
- Workers reload between jobs, never while one runs.
- Anything that outlives a request (threads, sockets) keeps container keys, not component instances.

## 11. Rack and middleware

**Endpoints are plain Rack apps inside the app's middleware stack.**

- Mount them in routes (`mount Hanami.app["sockets.endpoint"], at: "/sockets"`), so sessions, logging and
  security middleware run for them too.
- Never bypass the stack or require a particular server, beyond documented requirements (such as Rack full
  hijack for websockets).

## 12. Works without Hanami

**The core of each gem runs in any Ruby app;** Hanami is one integration.

- Core classes take their collaborators as constructor arguments and need no Hanami constants.
- The provider source is plain dry-system, so it works with any dry-system container.
- Hanami-only parts (CLI commands, view helpers, `Hanami.app` lookups) are a thin layer, loaded only when
  Hanami is present.

```ruby
# No Hanami needed:
cache = Mankai::Cache.new(store: Mankai::Cache::Stores::Memory.new, expires_in: 300)
```

## 13. Observability through notifications

**Events go on the app's `notifications` bus (dry-monitor),** not into custom logging hooks.

- Name events `mankai.<gem>.<event>` (`mankai.jobs.perform`, `mankai.cache.fetch`).
- Register every event up front, so apps can subscribe before the first one fires.
- Payloads carry what a subscriber needs (keys, ids, outcomes, timings), never secrets, tokens or message
  bodies.
- With no bus registered, events cost nothing.

## 14. No monkey patching

**Gems never change core, framework or third-party classes.** No refinements on `String`, no reopening
`Hanami::Action`, no patches to Puma, Rack or Sequel, and no JavaScript globals. If something needs a hook,
use a documented extension point or ask upstream for one.

## 15. A clear public API, carefully versioned

**Every class and method says whether apps may rely on it.**

- Mark everything with YARD `@api public` or `@api private`, and `@since`.
- Only `@api public` is a promise; private code can change in any release.
- Follow [Break Versioning](https://www.taoensso.com/break-versioning) and keep a
  [Keep a Changelog](https://keepachangelog.com/en/1.0.0/) `CHANGELOG.md` per gem.
- Code is checked with Hanakai's shared RuboCop config, copied into each gem.

## 16. Testable in isolation

**Components can be tested without booting the app, opening sockets or running servers.**

- Because collaborators are injected, specs pass fakes (`FakeClock`, a memory backend, a null store).
- Each gem ships test helpers for apps: RSpec matchers and Minitest assertions for jobs, shared examples for
  store and backend authors, and helpers to call a channel's `subscribe` and `receive` directly.
- Each gem's suite runs alone (`make test/<gem>`, e.g. `make test/jobs-sql`); the SQL gems run on every supported database.

## 17. Secure by default

**The safe choice is the default; the unsafe choice must be written down.**

- Required settings for anything security-related (allowed origins, token secrets); the app fails to boot
  without them.
- Validate everything that comes from outside with dry-schema before it reaches app code.
- Never derive what runs, or what is reachable, from incoming data.
- Generic error messages to clients; details go to logs and events.
- Database access through Sequel's bound parameters only.

## 18. Small, focused gems

**Each gem does one thing, and apps install only what they use.**

- A core gem per feature (`mankai-jobs`, `mankai-cache`), with adapters as separate gems
  (`mankai-jobs-sql`, `mankai-cache-sql`).
- Optional integrations (view helpers, CLI commands) load only when their framework is present.
- Gems depend on each other only when they must; shared code is copied before it is extracted, and
  extracted only into a gem with a clear job of its own.

---

## Review checklist

Before merging a change, check that:

- [ ] Everything that runs is visible in app code or written-out config; nothing is reachable by naming
      convention or chosen from incoming data.
- [ ] New services are container components injected with `Deps`; there is no class-level state.
- [ ] Components keep no per-request state; shared state is guarded and kept in one place.
- [ ] New data types are `Data.define` value objects.
- [ ] Expected failures return `Failure`; raised errors inherit from the gem's `Error` and say how to fix
      the problem.
- [ ] Business logic lives in operations and repos, not in jobs, channels or providers.
- [ ] It works inside a slice, with slice-prefixed keys.
- [ ] Secrets and per-environment values come from settings.
- [ ] Provider `start` builds objects only; threads and connections start on first use and after a fork.
- [ ] Long-lived threads look app code up in the container each time.
- [ ] Endpoints are Rack apps mounted in routes.
- [ ] The core works without Hanami loaded.
- [ ] New events are named `mankai.<gem>.<event>`, registered up front, and carry no secrets.
- [ ] Nothing outside the gem is patched.
- [ ] Every class and method has `@api` and `@since`; the changelog is updated.
- [ ] Specs need no booted app or open sockets; SQL changes pass on every database.
- [ ] Unsafe options are opt-in, and outside input is validated.
- [ ] The gem still does one thing; new dependencies are necessary.

