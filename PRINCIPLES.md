<p align="center">
  <img src="https://raw.githubusercontent.com/thisisibrahimd/mankai/main/assets/logo/mankai-logo.svg" alt="Mankai" width="72">
</p>

# Design principles

Mankai's gems plug into [Hanami](https://hanakai.org) 3 apps, so they follow the design principles
of the [Hanakai](https://hanakai.org) ecosystem (Hanami, Dry, and ROM). This page defines those
principles as concrete rules for human contributors, app developers, and coding agents.

These principles are Mankai's codification of Hanami 3.x guides and upstream Hanami, Dry, and ROM
codebases. They are not an official statement from the Hanakai team.

## How to use this document

Each principle has four parts:

- **Rule:** The core invariant.
- **Must / Must not:** Concrete requirements and anti-patterns enforced in code review.
- **Allowed exceptions:** Intentional boundaries and trade-offs. Do not fight or silently undo these.
- **Verify:** How to check compliance before merging.

If a proposed change conflicts with a principle, call out the tension explicitly in the PR or
OpenSpec proposal instead of quietly bending the rule.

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
12. [Independence from Hanami](#12-independence-from-hanami)
13. [Observability through notifications](#13-observability-through-notifications)
14. [No monkey patching](#14-no-monkey-patching)
15. [A clear, carefully versioned public API](#15-a-clear-carefully-versioned-public-api)
16. [Isolated testing](#16-isolated-testing)
17. [Secure defaults](#17-secure-defaults)
18. [Small, focused gems](#18-small-focused-gems)
19. [Drop beneath the surface](#19-drop-beneath-the-surface)
20. [First-class developer diagnostics](#20-first-class-developer-diagnostics)

---

## 1. Explicit over implicit

**Rule: Nothing happens unless app code or written configuration says so.** By reading the app, you
can trace every component that runs and why.

**Must:**
- Require explicit allowlists wherever outside callers or configuration name components (for
  example, `config.channels = {"chat" => "channels.chat"}` and explicit string job keys such as
  `enqueuer.call("jobs.import", ...)`).
- Mark non-component base classes and value/wrapper classes in Hanami apps with
  `# auto_register: false`.
- Document every default value in the gem's README and match the code's actual defaults 1:1.
- Warn with actionable fix instructions rather than silently mutating an app's resources. For
  example, Hanami 3.1's `Hanami::DB::SQLite::Pragmas` sets WAL and cache pragmas, but does not set
  a busy handler timeout; when a SQLite connection lacks `after_connect` / a busy handler, log a
  warning telling the user how to add one instead of mutating their connection.

**Must not:**
- Discover reachable endpoints, channels, or jobs by scanning class names or directories without an
  explicit allowlist or prefix check.
- Dispatch methods from incoming data (`public_send(params[:action])`, `const_get(user_input)`).
- Expose global entry points such as `Mankai.cache` or `Mankai::Jobs.enqueue`.
- Silently coerce arbitrary objects with `to_s` where strict types are expected (for example, cache
  keys must be explicitly supported types or raise `InvalidKeyError`).

**Allowed exceptions:**
- Hanami's uniform, documented file-path-to-container-key convention (`app/repos/book_repo.rb` ->
  `"repos.book_repo"`). This convention registers components in the container; it never decides what
  external callers can reach.
- Internal `public_send` on closed, hardcoded internal symbol lists or class-declared DSL callbacks
  (never on external input).

```ruby
# Good: channels reachable by clients are explicitly allowlisted.
config.channels = {"chat" => "channels.chat"}

# Bad: any class under app/channels/ becomes reachable by name.
```

**Verify:** Confirm no global accessors exist, no `public_send`/`const_get` touches external input,
and every default in `ProviderSource`/`Options` matches the gem's README table.

---

## 2. Dependency injection through the container

**Rule: Objects receive their collaborators through constructor arguments and `Deps[...]`, never by
reaching for globals or singletons.**

**Must:**
- Register every Mankai service as a container component (for example, `"cache"`,
  `"queue.enqueuer"`, `"sockets.broadcaster"`).
- Register gems through `Dry::System.register_provider_source(...)` so the app chooses the provider
  name, configuration, and start timing, and can hook lifecycle callbacks with
  `configure_provider(:name) { after(:start) { ... } }`.
- Look up optional collaborators (`"logger"`, `"notifications"`, `"i18n"`, `"db.gateway"`) by the
  container key configured in the provider's settings.
- Use constructor keyword arguments with injected collaborators in all core classes.

**Must not:**
- Store mutable runtime state in class variables (`@@var`), class/module instance variables,
  singletons (`Singleton`), or `.instance` methods.
- Reach into `Hanami.app[...]` inside core classes instead of taking the collaborator in
  `initialize`.

**Allowed exceptions:**
- Standard Zeitwerk `@gem_loader` memoization at require time.
- Immutable class-level DSL declarations configured at class definition time (such as
  `Dry::Configurable` settings, `Channel.params`, or `Performable` rules) and frozen constant
  registries.
- Process-scoped, mutex-guarded monotonic state in pure utility generators that have no container
  (such as `Mankai::ID::ULID`, which must still support deterministic `time:` and `random:`
  injection and post-fork PID resets).
- Optional CLI plugin registration hooks (`CLI.installers`) scoped strictly to `hanami` CLI
  commands.

```ruby
class Books::Show < Hanami::Action
  include Deps["cache", "repos.book_repo"]
end
```

**Verify:** Search `gems/*/lib/` for `@@`, `Singleton`, `.instance`, and mutable module/class
ivars; confirm every service is constructed with explicit collaborators.

---

## 3. Small, stateless, thread-safe components

**Rule: Container components are memoized once and shared across all threads, so they hold no
per-request state and synchronize all shared mutable state.**

Hanami 3.0 memoizes all container components by default (except in `test`; opt out via
`config.no_memoize`), web servers run multi-threaded (Puma), and Hanakai supports JRuby (true
parallel threads without a GVL). Code must be thread-safe even without a GVL.

**Must:**
- Keep component instance variables immutable after `initialize`.
- Pass per-request, per-job, or per-connection state as explicit arguments (`Envelope`,
  `Subscription`, `Message`, `Execution`).
- Give each component one focused responsibility, ideally behind `#call`.
- Guard every instance variable that is written after `initialize` with a `Mutex` or `Monitor` —
  including boolean flags, counters, `Set` registrations, and `attr_reader`s that read mutable
  state.
- Return copies (`.dup`) when exposing internal mutable collections from thread-safe classes.
- Use `ensure` blocks to reset in-progress flags (such as mailbox/worker drain loops) so an
  unhandled exception can never permanently wedge a queue or session.
- Use `Process.clock_gettime(Process::CLOCK_MONOTONIC)` for all timeouts, deadlines, and elapsed
  durations (never wall-clock `Time.now`).
- Add `# frozen_string_literal: true` to every Ruby file, `.freeze` every constant collection, and
  mark internal helper constants with `private_constant`.

**Must not:**
- Perform SQL queries, disk I/O, network I/O, or invoke arbitrary user/listener callbacks while
  holding a `Mutex` or `Monitor`.
- Share non-thread-safe third-party objects (such as `websocket-driver`) across threads without
  confining them to one thread or synchronizing every access.
- Expose raw internal mutable arrays or hashes via bare `attr_reader`.

**Allowed exceptions:**
- Short-lived, per-execution state objects instantiated fresh for a single run and never shared
  across threads (for example, `Runner::Execution` or `Steps::Step`).

```ruby
# Good: everything about the connection arrives as arguments.
def receive(subscription, message)
  ...
end
```

**Verify:** Audit every ivar mutated after `initialize` for mutex protection; verify no mutex is
held across DB/IO/callbacks; run concurrent stress regression specs.

---

## 4. Value objects for data

**Rule: Data travels as small, immutable value objects, not loose hashes or mutable records.**

**Must:**
- Define gem data records (`Envelope`, `Outcome`, `Entry`, `Stream`, `Message`, `Broadcast`,
  `Identity`, `Subscription`, `Limits`, `Frames::*`, `Id`) with `Data.define`.
- Produce updated copies with `#with(...)` instead of mutating fields in place.
- Convert edge representations (JSON payloads, database rows, raw options hashes) into value
  objects at the boundary.
- Copy before freezing caller-supplied hashes or arrays (`data.dup.freeze`) instead of mutating the
  caller's object with `data.freeze`.

**Must not:**
- Return loose, undocumented hashes from public inspection/query APIs when a value object fits.
- Use mutable `Struct.new` for shared or returned data records.

**Allowed exceptions:**
- Plain hashes at serialization/wire/storage boundaries (JSON, Sequel row hashes, Rack `env`,
  arbitrary user job arguments, and action `data` payloads).
- `Dry::Struct` in Hanami apps when typed coercions/schemas are needed for domain entities.
- Mutable per-run handles that represent an active cursor and are never shared across threads (for
  example, `Steps::Step`).

```ruby
Entry = Data.define(:value, :expires_at, :version) do
  def expired?(now) = !expires_at.nil? && expires_at <= now
end
```

**Verify:** Check new data types use `Data.define` and never mutate caller-owned collections.

---

## 5. Results as values

**Rule: Expected runtime outcomes return `Success`/`Failure` values; configuration bugs, domain
errors, and programming mistakes raise clear exceptions.**

Mankai follows the exact two-tier error convention used across upstream Hanami, Dry, and ROM:

| Situation | Mechanism | Example |
|---|---|---|
| Expected runtime or domain outcome (rejected subscribe, invalid job args, middleware halt, parse failure, token expired) | Return `Dry::Monads::Result` (`Success(val)` / `Failure(reason)`) | `enqueuer.call(...)` -> `Failure[:invalid_args, errors]`, `Tokens#verify` -> `Failure(:expired)` |
| Gem-domain, configuration, boot, or runtime error | Raise a subclass of `Mankai::<Gem>::Error < StandardError` with an actionable fix message | `ConfigurationError`, `InvalidKeyError`, `SerializationError`, `UnknownJobError` |
| Invalid Ruby method or constructor argument (programmer contract violation) | Raise Ruby's built-in `ArgumentError` (or `NotImplementedError` for abstract base methods) | `Stream.new("")`, `cache.fetch("k")` without a block, `ULID.generate(random: bad)` |

**Must:**
- Return `Success`/`Failure` from operations, enqueue pipelines, channel hooks, authentication, token
  verification, and parsers so callers pattern match instead of rescuing.
- Inherit every custom error class in a gem from that gem's base `Mankai::<Gem>::Error < StandardError`.
- Write actionable error messages that state both what went wrong and how to fix it (following
  Hanami's multi-line error style where helpful).
- Validate provider configuration at boot with explicit type checks so invalid settings raise
  `ConfigurationError` — never raw `NoMethodError` or `ArgumentError` from internal helpers.
- Guard enqueue/runtime entry points so bad caller input that belongs to the `Result` contract
  returns `Failure` instead of crashing with `NoMethodError` or `ArgumentError`.
- Preserve the underlying exception (`cause` / `original_exception`) when wrapping lower-level
  adapter errors.

**Must not:**
- Raise bare `RuntimeError` (`raise "something failed"`).
- Let `NoMethodError` or unguarded `ArgumentError`/`TypeError` escape provider `start` or `Result`-returning
  APIs like `Enqueuer#call`.
- Use exceptions for normal control flow such as rejected subscriptions, missing records, or
  invalid client frames.

**Allowed exceptions:**
- Standard Ruby `ArgumentError` for invalid low-level Ruby method/constructor arguments, and
  `NotImplementedError` for unimplemented abstract methods — matching upstream `hanami`,
  `hanami-action`, `hanami-view`, `dry-system`, `dry-operation`, and `rom`.
- `mankai-cache` returns `nil` on cache miss (and uses `exist?` to distinguish a cached `nil`) to
  stay idiomatic for Ruby cache stores rather than wrapping every read in `dry-monads`.

```ruby
case enqueuer.call("jobs.import", {file: path})
in Success(envelope) then ...
in Failure[:invalid_args, errors] then ...
in Failure(reason) then ...
end
```

**Verify:** Confirm zero bare `raise "..."` calls in `gems/*/lib/`, every custom error class
inherits from `<Gem>::Error`, and invalid provider config always raises `ConfigurationError`.

---

## 6. Separation of layers

**Rule: Each layer has one job — Actions handle HTTP, Jobs handle async boundaries, Channels handle
WebSocket boundaries, Operations hold business logic, Repositories handle storage, and Views render.**

**Must:**
- Keep jobs and channels thin, like Hanami actions: validate input, call a `Dry::Operation` (with
  `#transaction` rollback and optional `Dry::Operation::Extensions::Validation` where appropriate),
  and return or translate its `Result`.
- Keep business rules out of jobs, channels, providers, and views.
- Encapsulate database queries in repositories returning structs or value objects, never raw Sequel
  queries inside actions, jobs, or channels.
- Demonstrate this exact layering in `examples/demo_app` and in every gem's README and guides.

**Must not:**
- Put multi-step business logic, domain validation, or direct repository writes into demo app jobs,
  channels, or guide examples.
- Mix persistence adapter code into core feature gems.

**Allowed exceptions:**
- Using `Mankai::Jobs::Performable` directly inside a `Dry::Operation` when the user explicitly
  chooses the "operation as job" pattern (documented as an explicit option alongside thin jobs).
- Built-in framework glue jobs such as `MailerJob` whose sole responsibility is invoking a mailer.

```ruby
def receive(subscription, message)
  case message.name
  when "speak"
    post_message.call(room: subscription.params[:room], body: message.data["body"])
  else
    Failure(:unknown_action)
  end
end
```

**Verify:** Review `examples/demo_app` and docs guides to confirm jobs and channels delegate
business rules to operations rather than injecting repos directly.

---

## 7. Slices as boundaries

**Rule: Every slice has its own container, components, and providers, and imports dependencies from
the app or other slices explicitly.**

**Must:**
- Support registering Mankai providers independently inside any Hanami slice, including sharing the
  app's backend/store (`config.backend = Hanami.app["queue.backend"]`) without taking ownership of
  closing it when the slice stops.
- Namespace unqualified slice job keys with the slice name (`"admin:jobs.import"`) so keys never
  collide across slices.
- Ensure a slice's own job or channel class resolves its `Deps[...]` strictly from that slice's
  container (and explicit `import`/`export` or `shared_app_component_keys`).
- Support Hanami's partial slice loading (`HANAMI_SLICES=billing`) so a worker or process that loads
  only a subset of slices boots and operates cleanly without requiring unloaded slices.
- Support slice-specific `config/settings.rb` and slice-prefixed environment variables (for example,
  `ADMIN__DATABASE_URL`) where applicable.

**Must not:**
- Stop or disconnect a shared app-level backend or database pool when a slice provider stops.
- Assume every slice in `slices/` is loaded in the current process.

**Allowed exceptions:**
- **Explicit cross-slice qualified keys:** Calling `enqueuer.call("billing:jobs.charge", ...)` from
  another slice is an explicit cross-slice message (analogous to routing or HTTP), not an implicit
  container leak. The slice prefix on unqualified keys is a namespace convenience; execution-time
  `Deps[...]` inside the target job remain strictly isolated to the target slice's container.
  Document this distinction clearly wherever slice keys are explained.

**Verify:** Test every provider inside a slice sharing an app backend, verify slice-prefixed keys,
and test slice stop does not close the shared app backend.

---

## 8. Settings from the environment

**Rule: Secrets and per-environment configuration flow through `Hanami::Settings`, never hardcoded
in providers or edited into app files by installers.**

In Hanami 3.1, `Hanami::Settings` reads from `ENV`, then `config/settings/[HANAMI_ENV].yml`, then
`config/settings/default.yml`, then the setting's `default:`. Secrets belong in `ENV` only (never
committed YAML); non-secret per-environment values may live in YAML settings files.

**Must:**
- Read secrets, URLs, and origins from `target["settings"]` inside providers (validated at boot with
  `dry-types` constraints such as `Types::String.constrained(min_size: 32)`).
- List every setting a gem or backend needs in that gem's README.
- Keep installers (`hanami jobs install`, `hanami sockets install`, `Migration.install`) strictly
  additive: write migration or asset files and print the exact provider/settings/routes snippets for
  the developer to add manually.

**Must not:**
- Hardcode secrets, database URLs, or allowed origins inside providers or provider examples.
- Use `ENV[...]` directly in provider documentation snippets where `target["settings"]` belongs.
- Auto-edit the user's `config/settings.rb`, `config/providers/`, `config/app.rb`, or
  `config/routes.rb` from an installer.

**Allowed exceptions:**
- CLI/test helper overrides (such as `DATABASE_URL` in contributor test commands) outside app
  providers.

```ruby
class Settings < Hanami::Settings
  setting :sockets_token_secret, constructor: Types::String.constrained(min_size: 32)
end
```

**Verify:** Check all provider examples and READMEs for raw `ENV[...]` usage and confirm each gem's
README documents its required settings.

---

## 9. Cheap, lazy boot

**Rule: Requiring a gem and starting a provider build objects only; threads, background loops, and
extra database pools start lazily on first use and restart cleanly after a fork.**

Follow this five-stage lifecycle across every Mankai provider and backend:

| Stage | Allowed work | Forbidden work |
|---|---|---|
| `require "mankai/..."` | Set up Zeitwerk, require `version`/`errors`, register provider source, hook CLI if `Hanami::CLI` is already loaded. | Opening files/DBs, spawning threads, mutating global state. |
| Provider `prepare` | Require optional dependencies; register `notifications` events up front (matching `Hanami::Providers::Rack` and `DBLogging`) so `Hanami.prepare` apps can subscribe before `start`. | Starting threads, connecting to DBs. |
| Provider `start` | Validate configuration (must be idempotent if `dry-system` retries a failed `start`), instantiate objects, register components. | Spawning threads, running DB queries, allocating extra `Sequel.connect` pools eagerly. |
| First use / post-`fork` | Lazily spawn worker/listener/trimmer/expiry threads and separate polling pools when `@pid != Process.pid`; drop inherited parent handles rather than stopping them. | Assuming pre-fork threads or inherited DB sockets are still valid in child processes. |
| Provider `stop` | Gracefully join threads and disconnect **only** pools/resources owned by the gem (`!pool.equal?(app_db)`), even in publisher-only processes that never accepted inbound connections. | Disconnecting the app's own database pool; skipping backend cleanup when no connections were adopted. |

**Must:**
- Provide a `stop` step on every provider that releases every thread and owned pool acquired during
  `start` or later use.
- Track ownership explicitly before disconnecting any database pool or closing a shared backend.
- Use block-form `Sequel.connect` for any transient inspection handle so `Sequel::DATABASES` is not
  polluted.

**Must not:**
- Spawn threads inside `initialize` when that object is constructed during provider `start` (for
  example, `Backends::Async`).
- Allocate eager secondary DB pools (`quiet_copy`) in a factory called during `start`.

**Allowed exceptions:**
- Explicit foreground CLI processes (`hanami jobs start`) whose entire purpose is running workers
  and supervisors.

**Verify:** Assert `Thread.list.size` does not increase during `container.start(...)`; test forking
an *already-constructed* backend/provider; test `stop` leaves the app's own DB pool connected and
shuts down publisher-only background threads.

---

## 10. Code reloading in development

**Rule: Long-lived objects keep container keys, never app component instances, so Hanami 3.1's
in-place `Hanami.app.reload` works without restarting processes.**

**Must:**
- Resolve app jobs and channels from the container on every execution/message/subscribe rather than
  caching component instances at boot.
- Check for file changes on demand between jobs (zero background filesystem-watcher threads),
  matching `hanami-reloader`'s `FileChecker`.
- Reload workers strictly between jobs, never while a job is running.
- Warn clearly when a restart-only file (`config/app.rb`, `Gemfile`, `.env*`,
  `config/settings/*.yml`) changes if implementing custom reload loops.

**Must not:**
- Store resolved app component instances inside threads, sessions, hubs, or envelopes that outlive
  a single request or job.

**Allowed exceptions:**
- Holding a callable passed directly into provider config (for example, `config.authenticator`),
  provided apps can resolve container keys inside the callable.

**Verify:** Confirm `Envelope`, `ChannelMap`, `Session`, and `Hub` store string keys rather than
app component instances, and worker reload specs verify reloading occurs only when idle.

---

## 11. Rack and middleware

**Rule: HTTP and WebSocket endpoints are plain Rack 3 apps mounted in routes inside the app's
middleware stack.**

**Must:**
- Expose endpoints as plain Rack callables (`#call(env)`) mountable via
  `mount Hanami.app["sockets.endpoint"], at: "/sockets"` so sessions, logging, CSP, and
  route-scoped middleware (which run post-routing in Hanami 3.1) apply normally.
- Rely only on standard Rack contracts (such as Rack full hijack `env["rack.hijack?"]` /
  `env["rack.hijack"]`), never server-specific internals.

**Must not:**
- Couple gem `lib/` code or gemspec runtime dependencies to Puma or any specific web server.
- Bypass the Rack middleware stack.

**Allowed exceptions:**
- Using Puma in integration tests (for example, `websocket_spec.rb`) to exercise real Rack full
  hijack end-to-end.

**Verify:** Confirm zero server-specific runtime dependencies in gemspecs and endpoints work with
any Rack 3 compliant mock/server.

---

## 12. Independence from Hanami

**Rule: Every gem's core works in any Ruby 3.3+ app; Hanami is an optional integration layer.**

**Must:**
- Keep all core classes free of `Hanami` constants and accept plain collaborators in constructors.
- Implement provider sources with plain `Dry::System::Provider::Source` so they work in any
  `dry-system` container.
- Gate optional Hanami integrations cleanly:
  - Check `defined?(::Hanami.app?) && ::Hanami.app?` or `Hanami.bundled?("...")` before touching
    Hanami APIs.
  - When opportunistically requiring an optional gem, guard the exact `LoadError` path so broken
    transitive dependencies are never swallowed:
    ```ruby
    begin
      require "optional/gem"
    rescue LoadError => exception
      raise unless exception.path == "optional/gem"
    end
    ```
  - When a user explicitly enables an optional extension whose gem is missing, raise an actionable
    error naming the exact gem to add to `Gemfile`.
- Document standalone (non-Hanami) usage in each gem's README without listing Hanami as a hard
  requirement.

**Must not:**
- Add `hanami` as a runtime dependency in any Mankai gemspec.
- Autoload Hanami-only files (`cli.rb`, `hanami_diagnostics.rb`) via Zeitwerk when Hanami is absent.

**Allowed exceptions:**
- Optional files explicitly ignored by Zeitwerk and loaded only when Hanami is present (`cli.rb`,
  `hanami_diagnostics.rb`, `view_helpers.rb`) or explicitly required by the user (`testing.rb`).

```ruby
# Works in plain Ruby with no Hanami loaded:
cache = Mankai::Cache.new(store: Mankai::Cache::Stores::Memory.new, expires_in: 300)
```

**Verify:** Run every gem's unit suite standalone (without `hanami` in the bundle) and inspect all
gemspecs for zero `hanami` runtime dependencies.

---

## 13. Observability through notifications

**Rule: Runtime events go on the app's `notifications` bus (`dry-monitor`), and logs use structured
fields compatible with Hanami 3's `Hanami::UniversalLogger`.**

**Must:**
- Name every event `mankai.<gem>.<event>` (for example, `mankai.jobs.perform`,
  `mankai.cache.fetch`, `mankai.sockets.connect`).
- Register every event up front (in provider `prepare` when a bus is present, and in `Instrumenter`
  initialization) so subscribers can attach before the first event fires.
- Make instrumentation zero-cost when no `notifications` bus is registered (`Instrumenter::NULL`) —
  skip payload construction work when unused.
- Log structured keyword fields (and tags via `logger.tagged(...)` when supported) rather than
  interpolated strings where structured data exists, so Hanami 3.0.3's default
  `config.logger.filters` (`["passw", "secret", "token", "_key", "crypt"]`) automatically redacts
  sensitive keys. Fall back cleanly when given a plain stdlib `Logger`.
- Keep every gem's documented event list in exact 1:1 parity with the events registered in code.

**Must not:**
- Include credentials, tokens, cache values, or WebSocket message bodies in event payloads or logs.
- Fall back to bare `Kernel#warn` inside runtime components when a logger or notifications bus is
  available.

**Allowed exceptions:**
- **`mankai-jobs` `Envelope` and `Outcome` in event payloads:** Consistent with Hanami's own
  `RackLogger` (`event[:env]`) and `SQLLogger` (`query:`), `mankai.jobs.*` events pass `envelope:`
  and `outcome:` so APM and custom subscribers can inspect job metadata and timing. Mankai itself
  never injects secrets into payloads; docs must advise apps not to pass raw secrets as job
  arguments or log raw `envelope.args` unfiltered.

**Verify:** Verify all events are registered up front before any operation runs, match the README
event table 1:1, and check `Instrumenter#register` is thread-safe.

---

## 14. No monkey patching

**Rule: Gems never modify Ruby core, framework, third-party classes, or JavaScript globals.**

**Must:**
- Use documented upstream extension points (provider sources, Rack middleware, `Hanami::CLI`,
  `Hanami::Diagnostics`, view helper modules included explicitly by the app).
- Ship browser JavaScript (`mankai-sockets.js`) as a pure ES module with explicit exports and zero
  `window`/`globalThis` mutations.

**Must not:**
- Reopen Ruby core classes (`String`, `Hash`, `Array`), Hanami classes (`Hanami::Action`), Puma,
  Rack, or Sequel classes in `lib/`.
- Add Ruby refinements (`refine`/`using`) on core or third-party classes.
- Attach globals to `window` or `globalThis` in JavaScript.

**Allowed exceptions:**
- None in `lib/` or shipped JS. (Test-only doubles or temporary test helpers in `spec/` must always
  clean up in `ensure`/`around` hooks.)

**Verify:** Search `gems/*/lib/` for `refine`, `using`, and reopened external namespaces; verify
`gems/mankai-sockets/js/mankai-sockets.js` exports functions without touching `window`/`globalThis`.

---

## 15. A clear, carefully versioned public API

**Rule: Every class, module, constant, attribute reader, and method declares its stability with
YARD `@api` and `@since`, follows Break Versioning, and conforms to Hanakai's RuboCop config.**

**Must:**
- Annotate every class, module, `Data.define`, `attr_reader`, and method (both public and private)
  with `@api public` or `@api private` and the exact `@since X.Y.Z` version that introduced it.
- Ensure `private` methods are always marked `@api private` (never `@api public`) and class/method
  `@api` tags do not contradict each other.
- Follow [Break Versioning](https://www.taoensso.com/break-versioning) (explicit version bumps via
  `changie`, never `auto`) and [Keep a Changelog](https://keepachangelog.com/en/1.0.0/) format in
  each gem's `CHANGELOG.md` (with release dates `YYYY-MM-DD`).
- Keep every gem's `.rubocop.yml` an exact pinned copy of Hanakai's shared RuboCop config
  (`make lint/config` to refresh; never hand-edit).

**Must not:**
- Hand-edit `CHANGELOG.md` (always add Changie fragments via `make changie/new GEM_NAME=...`).
- Break an `@api public` contract in a patch release.
- Ship new APIs with a stale `@since` from an earlier version.

**Allowed exceptions:**
- Outer namespace reopening lines (`module Mankai`, `module Jobs`, `module SQL`) in nested files do
  not need repeated YARD blocks when the primary module file documents them.

**Verify:** Run `make lint/all` (RuboCop, ShellCheck, changelog check, and YARD `@api`/`@since`
check) on every PR.

---

## 16. Isolated testing

**Rule: Every component can be unit-tested without booting an app, opening sockets, or sleeping on
wall clocks.**

**Must:**
- Load `hanami/prepare` (not `hanami/boot`) in Hanami app `spec_helper.rb` files so single-file
  spec runs stay fast and lazy.
- Test components by instantiating them directly with injected fakes (`FakeClock`, memory backend,
  null store) rather than resolving from a booted container.
- Ship test helpers for app and adapter authors, supporting both RSpec and Minitest (matching
  Hanami 3.0's dual-framework support and ROM's `ROM::Lint` contract model):
  - App matchers/assertions (for example, `have_enqueued_job`, `have_broadcast`).
  - Shared contract examples for every pluggable store or backend (`mankai-cache`, `mankai-jobs`,
    `mankai-sockets`).
- Include a Zeitwerk eager-load spec (`loading_spec.rb`) in every gem.
- Keep each gem's suite runnable independently (`make test/<gem>`) and run SQL gems across the full
  supported database matrix (`SQLite`, `PostgreSQL`, `MySQL`, `MariaDB`).
- Write a regression spec for every bug fix — including forking an *already-constructed* backend
  when testing fork safety.
- Mock only your own interfaces, and avoid test doubles in end-to-end request/integration specs.

**Must not:**
- Rely on wall-clock `sleep` in unit specs when an injectable clock or `Queue` synchronization can
  make the test deterministic.
- Leave skipped scaffold placeholders (`xit`) in committed specs.

**Allowed exceptions:**
- Targeted end-to-end integration specs that intentionally test OS/server primitives (such as real
  Rack hijack over a loopback socket in `websocket_spec.rb`, `Process.fork` specs, or `demo_app`
  Postgres request specs).

**Verify:** Run `make test/all` (and `make test/matrix` for SQL changes).

---

## 17. Secure defaults

**Rule: The safe choice is the default; any unsafe choice must be written down explicitly.**

**Must:**
- Refuse to boot (`ConfigurationError`) when required security settings (`allowed_origins`,
  `token_secret`, `authenticator` unless `allow_anonymous: true`) are missing or too short.
- Default serializers to safe, non-code-executing formats: `mankai-jobs` uses strict JSON, and
  `mankai-cache` defaults to `:json` (from `0.2.0`), requiring explicit opt-in for `:marshal`.
- Bound decompression (`Zlib::Inflate`) output size to protect against zip-bomb payloads.
- Validate all external input with `dry-schema` before it reaches app code, checking **key
  presence** (`hash.key?(field)`) before type checks so `false` and `null` cannot silently bypass
  validation.
- Enforce configured byte/count limits consistently on every inbound and outbound frame (including
  `subscribed`, `broadcast`, and `ack` payloads).
- Use timing-safe comparison (`Rack::Utils.secure_compare`) for token/signature verification.
- Return generic error messages to external clients (`"invalid"`, `"unauthorized"`, `"internal"`);
  send detailed diagnostics only to server logs and notifications.
- Use Sequel's query DSL and bound parameters for 100% of SQL access — never interpolate values
  into SQL strings or `Sequel.lit`.
- Validate any SQL/Ruby identifier interpolated into ERB migrations (`table`, `table_prefix`)
  against `/\A[a-z_][a-z0-9_]*\z/` before rendering or `eval`.
- Hash filesystem cache keys (SHA-256) so user keys can never traverse paths.

**Must not:**
- Provide an "allow all origins" default or wildcard TLD origins (`*.com`).
- Send authentication tokens in WebSocket URL query strings.
- Interpolate unvalidated configuration or user data into SQL or `eval`.

**Allowed exceptions:**
- Explicit, documented opt-ins written by the app developer (`allow_anonymous: true`,
  `serializer: :marshal` on strictly private/trusted cache storage).

**Verify:** Confirm zero `Sequel.lit` calls, test invalid/malformed inputs (`false`, `null`,
oversized payloads, malicious `table_prefix`), and confirm missing security settings raise
`ConfigurationError`.

---

## 18. Small, focused gems

**Rule: Each gem does one job, adapters live in separate gems, and gemspecs declare only what they
need and package only runtime files.**

**Must:**
- Split each feature into a storage-agnostic core gem (`mankai-jobs`, `mankai-cache`,
  `mankai-sockets`) and separate adapter gems (`mankai-jobs-sql`, `mankai-cache-sql`,
  `mankai-sockets-sql`).
- Declare every runtime dependency that a gem directly `require`s in its own `.gemspec` (never rely
  silently on transitive dependencies from sibling gems).
- Pin sibling core gem dependencies in SQL adapters with patch-only constraints (`~> x.y.0`).
- Use explicit gemspec `files` lists (following Hanakai's `repo-sync` template: `CHANGELOG.md`,
  `LICENSE`, `README.md`, `<gem>.gemspec`, `lib/**/*`, plus explicit runtime assets like
  `js/mankai-sockets.js`).
- Keep gemspec metadata consistent across all gems (`authors = ["Mankai contributors"]`,
  `required_ruby_version = ">= 3.3"`, `rubygems_mfa_required = "true"`, `source_code_uri`,
  `changelog_uri`, `github_repo`).
- Copy tiny shared helpers before extracting; extract into a separate gem (like `mankai-id`) only
  when it has a clear standalone job.

**Must not:**
- Package test files (`spec/`, `js/test/`, `js/package.json`) into built `.gem` archives.
- Leave unused `require` statements, dead helper methods, or unreferenced asset copies in the repo.

**Allowed exceptions:**
- Small, single-purpose runtime dependencies that are autoloaded lazily via Zeitwerk (such as
  `fugit` in `mankai-jobs`) so apps pay zero load cost when unused.

**Verify:** Inspect `Gem::Specification.load(...)` for every gem: confirm no test files are
packaged and every direct `require` in `lib/` is declared in `runtime_dependencies`.

---

## 19. Drop beneath the surface

**Rule: Make the common path effortless without trapping apps inside a walled garden.**

Inspired by Hanami 2/3's design ("easy things easy, hard things possible"), Mankai's high-level
APIs should compose cleanly over standard Ruby and Hanakai primitives rather than hiding them.

**Must:**
- Accept and expose underlying primitives where advanced users need them (for example, passing an
  existing `Sequel::Database` or ROM gateway, custom `Mankai::Jobs::Backend` / `Mankai::Cache::Store`
  / `Mankai::Sockets::Backend` objects, custom serializers, or custom Rack middleware around mounted
  endpoints).
- Document the contract for building custom stores, backends, and serializers in each gem's README.
- Generate editable, idempotent migrations that belong to the app ("This migration is yours: adapt
  it as needed").

**Must not:**
- Lock apps into private wrapper types that prevent using standard Sequel, ROM, Rack, `dry-schema`,
  or `dry-system` features directly.

**Allowed exceptions:**
- Internal wire/transport abstractions (`Transport::Reactor`, `Transport::Socket`, `Mailbox`) that
  are explicitly `@api private` so internals can evolve safely.

**Verify:** Confirm custom backends/stores/serializers can be plugged in via plain Ruby objects
without subclassing internal private classes.

---

## 20. First-class developer diagnostics

**Rule: When a common setup or runtime error happens in development, tell the developer exactly
what broke and how to fix it — both in exception messages and on Hanami 3.1's error page.**

**Must:**
- Ship `Hanami::Diagnostics` integrations via `spec.metadata["hanami_diagnostics"]` in SQL and
  integration gems for common setup failures (for example, missing jobs/cache/sockets tables
  offering to run `hanami db migrate` or `hanami <feature> install`).
- Keep diagnostic files ignored by Zeitwerk and free of runtime cost in production/test
  (`Hanami::Diagnostics` is only loaded by `hanami-webconsole` in development).
- Include actionable next steps in every `ConfigurationError` and CLI error message.

**Must not:**
- Require `hanami-webconsole` or assume `Hanami::Diagnostics` exists at normal gem require time.

**Allowed exceptions:**
- Pure standalone utility gems with no setup/migration failure modes (such as `mankai-id`).

**Verify:** Confirm SQL gems declare `spec.metadata["hanami_diagnostics"]`, keep diagnostic files
ignored in `gem_loader`, and unit-test each diagnostic's `applies?`, `title`, `explanation`, and
`fix`.

---

## Review checklist

Before merging any change, verify every applicable item:

1. [ ] **Explicit over implicit:** Everything reachable or runnable is written explicitly; no
       `public_send`/`const_get` on external input; defaults match README tables 1:1.
2. [ ] **DI through the container:** Services are container components injected via constructor
       kwargs/`Deps`, with no `@@` vars or global mutable state.
3. [ ] **Stateless, thread-safe:** All post-init ivars (including booleans and readers) are
       mutex-guarded (JRuby-safe); no SQL/IO/callbacks under a lock; `ensure` guards drain loops;
       monotonic clock used for timings/timeouts.
4. [ ] **Value objects:** New data types use `Data.define` and never mutate/freeze caller hashes in
       place (`dup.freeze`).
5. [ ] **Results & errors:** Expected outcomes return `Success`/`Failure`; custom errors inherit
       from `<Gem>::Error` with fix instructions; boot/enqueue validation never leaks `NoMethodError`
       or unguarded `ArgumentError`; zero bare `raise "..."`.
6. [ ] **Separation of layers:** Business logic lives in operations and repositories, not in jobs,
       channels, providers, or views (including `examples/demo_app` and docs).
7. [ ] **Slices as boundaries:** Works inside a slice with slice-prefixed keys and shared app
       backends (without closing shared backends on slice stop), and tolerates `HANAMI_SLICES`.
8. [ ] **Settings:** Secrets come from `Hanami::Settings` (ENV only, never hardcoded or in YAML);
       installers never edit app settings/providers/routes; README lists needed settings.
9. [ ] **Cheap, lazy boot:** `prepare` registers events; `start` spawns 0 threads and opens 0 extra
       DB pools (and is retry-safe); threads/pools start lazily & rebuild after `fork`; `stop`
       cleans up owned resources only, even on publisher-only processes.
10. [ ] **Code reloading:** Long-lived objects hold container keys, never app component instances;
        workers reload on demand strictly between jobs.
11. [ ] **Rack & middleware:** Endpoints are plain Rack 3 apps mounted in routes with zero server
        coupling.
12. [ ] **Independence from Hanami:** Core works without `hanami` loaded; optional requires guard
        exact `LoadError#path`; zero `hanami` runtime deps in gemspecs.
13. [ ] **Observability:** Events are named `mankai.<gem>.<event>`, registered up front, zero-cost
        without a bus, and match READMEs 1:1; logs use structured kwargs/tags when available.
14. [ ] **No monkey patching:** Zero refinements or reopened external classes in `lib/`; JS is a
        pure ES module with zero globals.
15. [ ] **Public API:** Every class, method, and `attr_reader` has accurate `@api` and `@since`;
        private methods are never `@api public`; Changie fragment added; `.rubocop.yml` untouched.
16. [ ] **Isolated testing:** Specs need no booted app or wall-clock `sleep`; regression spec added
        (including pre-fork backend tests where relevant); `loading_spec.rb` present; SQL passes
        matrix.
17. [ ] **Secure defaults:** Unsafe options are explicit opt-in (`:json` cache default in `0.2.0`);
        `dry-schema` checks key presence (`false`/`null` rejected); payload/decompression sizes
        bounded; 100% Sequel bound params; ERB identifiers validated against
        `/\A[a-z_][a-z0-9_]*\z/`.
18. [ ] **Small, focused gems:** Every direct `require` is declared in `.gemspec`; no test files
        packaged in `.gem`; no dead code or unused requires.
19. [ ] **Drop beneath the surface:** Underlying primitives (`Sequel::Database`, custom
        stores/backends/serializers) remain accessible without subclassing private internals.
20. [ ] **Developer diagnostics:** Common setup/missing-table errors ship `Hanami::Diagnostics`
        via gemspec metadata with actionable fix text.
