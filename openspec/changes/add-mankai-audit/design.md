# Design

This is the implementation reference for mankai-audit and mankai-audit-sql. It names every
constant, method, file, column and SQL statement the specs rely on. Behavior is defined by the
specs under `specs/`; if this document and a spec disagree, the spec wins and the conflict is a
bug in this document. Motivation is in proposal.md.

## Context

- The repo's conventions apply as written in AGENTS.md and PRINCIPLES.md: gems under `gems/`,
  Zeitwerk loaders, dry-system provider sources registered at require time, `Data.define` values,
  dry-monads Results for expected outcomes, events on the `notifications` bus, no globals, YARD
  `@api`/`@since` on everything, Hanakai's pinned RuboCop config, changie fragments, RSpec suites
  per gem, SQL gems tested on SQLite, PostgreSQL, MySQL and MariaDB.
- mankai-cache / mankai-cache-sql are the closest models: copy their structure (entry files,
  `gem_loader`, `Instrumenter`, provider `store` setting with a factory, `SQL.store`, `Migration`
  with `render`/`install`/`apply`, SQLite busy-handler warning). mankai-jobs is the model for the
  CLI (`Hanami::CLI.register`, `CLI.installers`, `Output`) and for test helpers.
- Hanami 3.0 memoizes components, so every component here is built once and shared by threads.
- Ids come from mankai-id 0.1.x (`Mankai::ID::IdType`), lowercase ULIDs, monotonic per process.

## Goals / Non-Goals

**Goals:**
- An event exists in the log if and only if the business change it describes committed.
- Any change to stored audit rows is either rejected by the database or detected by `verify`.
- Every guarantee is tested on all four databases.

**Non-Goals:**
- Asynchronous or remote delivery, outbox tables, automatic capture of data changes.
- Protecting against a database superuser who rewrites every row and head consistently; the
  defence is exporting `hanami audit heads` to write-once storage, which the docs recommend.
- Querying inside `metadata` with SQL.

## Decisions

### D1. Two gems, like every Mankai feature
`mankai-audit` holds everything that does not need SQL: values, recorder, context, middleware,
hashing, verification, memory store, provider, CLI and test helpers. `mankai-audit-sql` holds
the Sequel store and migration. Alternative: one gem with an optional Sequel dependency;
rejected by PRINCIPLES.md 18.

### D2. Explicit recording
App code calls `recorder.record`. No callbacks, no ROM plugin. Alternative: a ROM changeset
plugin; rejected because it hides what runs (PRINCIPLES.md 1) and cannot record non-data actions.

### D3. Context without globals
`ContextScope` is a container component. All `ContextScope` instances share one fixed fiber-storage
key (`Fiber[:mankai_audit_contexts]`) holding an immutable Hash keyed by the scope instance (`self`),
so app and slice scopes never mix, no dynamic Symbols are allocated per instance, and fiber storage
gives per-request isolation plus inheritance into child threads. The middleware receives `scope:` as
either a `ContextScope` or a zero-arg callable resolved per request (e.g. `-> { Hanami.app["audit.context"] }`),
keeping core strictly Hanami-free and reload-safe. Alternative: `Mankai::Audit.with_context` module
functions; rejected as global state.

### D4. One chain per tenant, with a head row
`chain_key` is `tenant_id` or `"__global__"`. The next sequence and previous hash come from the
chain's row in `<prefix>chain_heads`, locked for the append. A head row exists even after a
full purge, and a reject-delete trigger keeps chains from disappearing. Alternative: read
`MAX(sequence)` from events; rejected because it can't be locked portably and loses the head
after a purge.

### D5. Hash the stored text
`changes` and `metadata` are serialized once to canonical JSON when recorded. That exact text
is stored and embedded in the hash document; verification hashes the stored text without
parsing it. Hashes therefore never depend on the json gem version that verifies them, and a
corrupted JSON text is reported as `:hash_mismatch` rather than crashing verify.

### D6. Times as fixed-width UTC strings in SQL
Every SQL time column holds `TIME_FORMAT` text (27 characters). Lexicographic order equals time
order, values round-trip exactly on all four databases without time-zone settings or MySQL's
`fractional_seconds`, and hashes are reproducible. Alternative: native timestamp columns;
rejected because their round trip depends on Sequel and server time-zone settings.

### D7. Exact collations
String columns use `collate: :C` (`COLLATE "C"`) on PostgreSQL, `utf8mb4_0900_bin` on MySQL and
`utf8mb4_nopad_bin` on MariaDB (both NO PAD, so trailing spaces count), with utf8mb4 tables;
SQLite's default `BINARY` is already exact. Filters are case-sensitive and ordering is byte order on
every database. Because `trilogy` 2.x tags columns with collation IDs >= 256 (`utf8mb4_0900_bin` = 309,
`utf8mb4_nopad_bin` = 1070) as `Encoding::BINARY`, the SQL store normalizes every read String to
UTF-8 before building value objects or hashing. `chain_heads` is also sorted in Ruby.

### D8. Results only where input may come from outside
`query` and `history` return `Success(Page)`/`Failure(:invalid_cursor)` because cursors come
from request parameters. Everything else returns a value or raises, because its failures are
programming errors or infrastructure faults (PRINCIPLES.md 5). Recording raises on store
failure so the enclosing business transaction rolls back.

### D9. Append-only by triggers, least privilege by documented grants
Triggers stop accidental and ad-hoc changes from every role. Grants (README) stop a compromised
app role. Purge enables deletes for one transaction only: `SET LOCAL` on PostgreSQL, a session
variable reset in `ensure` on MySQL, and dropping and recreating one trigger inside the
transaction on SQLite.

### D10. The migration belongs to the app
Like the other SQL gems, the installer writes an ERB-rendered Sequel migration into the app. It
is idempotent. Unlike them, `down` refuses to drop tables, because rolling back must never
destroy an audit log.

## Gem layout

```
gems/mankai-audit/
  .changes/0.1.0.md            (created by changie at release; not by hand)
  .changes/header.tpl.md       .changes/unreleased/.gitkeep
  .changie.yaml  .rspec  .rubocop.yml  CHANGELOG.md  LICENSE  README.md
  mankai-audit.gemspec
  lib/mankai-audit.rb                         # require_relative "mankai/audit"
  lib/mankai/audit.rb                         # loader, requires, constants, Mankai::Audit.diff (delegates), provider source
  lib/mankai/audit/version.rb                 # VERSION = "0.1.0"
  lib/mankai/audit/errors.rb
  lib/mankai/audit/actor.rb  target.rb  context.rb  context_scope.rb  middleware.rb
  lib/mankai/audit/event.rb  chain_record.rb  chain_head.rb  checkpoint.rb  page.rb
  lib/mankai/audit/verification_result.rb  verification_failure.rb  purge_result.rb
  lib/mankai/audit/normalizer.rb  canonical_json.rb  hashing.rb  cursor.rb  diff.rb
  lib/mankai/audit/chain_verifier.rb  instrumenter.rb  recorder.rb  store.rb
  lib/mankai/audit/stores/memory.rb
  lib/mankai/audit/provider_source.rb
  lib/mankai/audit/cli.rb                     # ignored by the loader; required when Hanami CLI is loaded
  lib/mankai/audit/testing.rb                 # ignored by the loader; required by test suites
  lib/mankai/audit/testing/store_examples.rb  # ignored by the loader (RSpec shared examples)
  lib/mankai/audit/testing/store_contract.rb  # ignored by the loader (Minitest contract module)
  spec/spec_helper.rb  spec/support/{helpers,rspec}.rb  spec/unit/**  spec/integration/loading_spec.rb  spec/integration/**

gems/mankai-audit-sql/
  .changes/header.tpl.md  .changes/unreleased/.gitkeep  .changie.yaml  .rspec  .rubocop.yml
  CHANGELOG.md  LICENSE  README.md  mankai-audit-sql.gemspec
  lib/mankai-audit-sql.rb                     # require_relative "mankai/audit/sql"
  lib/mankai/audit/sql.rb                     # loader, SQL.store, SQL.database, installer hook
  lib/mankai/audit/sql/version.rb             # VERSION = "0.1.0"
  lib/mankai/audit/sql/store.rb  tables.rb  triggers.rb  migration.rb  diagnostics.rb
  lib/mankai/audit/sql/hanami_diagnostics.rb  # ignored by the loader; registers MissingTables when Hanami::Diagnostics loaded
  lib/mankai/audit/sql/templates/create_mankai_audit_tables.rb.erb
  spec/spec_helper.rb  spec/support/{database,helpers,rspec}.rb  spec/unit/**  spec/integration/loading_spec.rb  spec/integration/**
```

Gemspecs copy mankai-sockets' fields (`authors = ["Mankai contributors"]`, no `email`, license
MIT, homepage, metadata keys, `required_ruby_version ">= 3.3"`) but take `files` and
`extra_rdoc_files` from mankai-id: `files = Dir["CHANGELOG.md", "LICENSE", "README.md",
"<gem>.gemspec", "lib/**/*"]` and `extra_rdoc_files = ["README.md", "CHANGELOG.md", "LICENSE"]`
(mankai-sockets lists `PROTOCOL.md` and `js/**`, which these gems don't have),
with `source_code_uri` and `changelog_uri` pointing at the new directories. `mankai-audit-sql.gemspec`
also sets `spec.metadata["hanami_diagnostics"] = "lib/mankai/audit/sql/hanami_diagnostics.rb"`.
LICENSE files credit `Mankai contributors`. Descriptions: mankai-audit "Append-only, tamper-evident
audit logs for Hanami apps: an explicit recorder, per-tenant hash chains, verification, retention,
a memory store and test helpers. No Hanami dependency."; mankai-audit-sql "A Sequel store for
mankai-audit on PostgreSQL, MySQL, MariaDB and SQLite, with append-only triggers."

- mankai-audit runtime dependencies: `dry-monads ~> 1.6`, `dry-system ~> 1.1`,
  `mankai-id ~> 0.1.0`, `zeitwerk ~> 2.6`. Summary: `Tamper-evident audit logs for Hanami apps`.
- mankai-audit-sql runtime dependencies: `mankai-audit ~> 0.1.0`, `sequel ~> 5.70`,
  `zeitwerk ~> 2.6`. Summary: `SQL database store for mankai-audit`.

Zeitwerk: `Mankai::Audit.gem_loader` follows `Mankai::Jobs.gem_loader` (tag `mankai-audit`,
`GemInflector` on `mankai-audit.rb`) and ignores `mankai-audit.rb` and
`mankai/audit/{cli,errors,testing,version}.rb` plus `mankai/audit/testing/`. It inflects
`"cli" => "CLI"` and `"canonical_json" => "CanonicalJSON"`. The SQL loader follows
`Mankai::Cache::SQL.gem_loader`, ignoring `mankai-audit-sql.rb`, `version.rb`,
`hanami_diagnostics.rb`, and `templates/`, inflecting `"sql" => "SQL"`.

`Mankai::Audit` is a module, like `Mankai::Jobs`. `lib/mankai/audit.rb` requires `date`, `digest`,
`dry/monads`, `dry/system`, `ipaddr`, `json`, `mankai/id`, `time` and `zeitwerk`, and ends with
`Dry::System.register_provider_source(:audit, group: :mankai_audit, source: ProviderSource)`
and then `require_relative "audit/cli" if defined?(Hanami::CLI::Commands::App::Command)`.
`lib/mankai/audit/sql.rb` ends with
`CLI.installers.register(:sql, SQL::Migration.method(:install)) if defined?(CLI.installers)` inside
`module Mankai::Audit` (supporting `[]=` as an alias on `InstallerRegistry`).

Middleware loads Rack lazily on first use with an exact `LoadError` guard (`begin; require "rack/request";
rescue LoadError => e; raise unless e.path == "rack/request"; raise ConfigurationError, "Mankai::Audit::Middleware
requires the rack gem"; end`), keeping `rack` out of runtime dependencies while passing `GemspecChecks::RequireScanner`
and `Mankai/ExactLoadErrorGuard` (`PRINCIPLES.md` #12, #18).

## Public API (mankai-audit)

Every class, module, constant and method below is `@api public @since 0.1.0` unless marked
private. Everything else is `@api private @since 0.1.0`.

### Constants (`Mankai::Audit`)

```ruby
EVENT_ID = Mankai::ID::IdType.new(prefix: "aud")
GLOBAL_CHAIN = "__global__"
TIME_FORMAT = "%Y-%m-%dT%H:%M:%S.%6NZ"
ZERO_HASH = ("0" * 64).freeze
DEFAULT_REDACT_KEYS = %w[password password_confirmation password_digest token access_token
  refresh_token secret api_key private_key otp].freeze
DEFAULT_MAX_PAYLOAD_BYTES = 65_536
```

`Mankai::Audit.format_time(time)` returns `time.getutc.strftime(TIME_FORMAT)` (never `utc`,
which mutates and fails on frozen Times). `Mankai::Audit.parse_time(string)` first checks
`string.is_a?(String) && string.encoding.ascii_compatible? && string.valid_encoding?` (raising
`ArgumentError, "invalid time"` otherwise), checks
`string.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z\z/)`, parses with
`Time.iso8601(string).getutc` (rescuing `Time.iso8601`'s `ArgumentError` and re-raising
`ArgumentError, "invalid time"`), and verifies the round trip `format_time(result) == string`.

### Errors (`errors.rb`)

```ruby
class Error < StandardError; end
class ConfigurationError < Error; end
class InvalidEventError < Error; end    # "invalid <field>: <reason>"
class StoreError < Error; end
class RetentionError < Error; end
```

`<field>` is one of `action actor target tenant_id request_id ip_address user_agent changes
metadata`. Messages are plain (no gem-name prefix), like the other gems. Exact messages the
specs fix:

| Raised by | Class | Message |
|---|---|---|
| `Recorder.new` | ConfigurationError | `store must respond to <missing methods joined by ", ">` |
| `Recorder.new` | ConfigurationError | `context must be a Mankai::Audit::ContextScope` |
| `Recorder.new` | ConfigurationError | `redact_keys must be an Array of Strings or Symbols, got <inspect>` |
| `Recorder.new` | ConfigurationError | `max_payload_bytes must be a positive Integer, got <inspect>` |
| `Recorder.new` | ConfigurationError | `retention_period must be nil or a positive Integer of seconds, got <inspect>` |
| `Recorder.new` | ConfigurationError | `clock must respond to call` |
| `Recorder.new` | ConfigurationError | `instrumenter must respond to instrument` |
| `record` | StoreError | `could not append audit event: <class>: <message>` |
| other recorder methods | StoreError | `audit store failed: <class>: <message>` |
| `purge` | ConfigurationError | `retention_period is not set` |
| `purge` | RetentionError | `before (<format_time(before)>) is newer than the retention limit (<format_time(limit)>)` |
| `ContextScope#update` | ConfigurationError | `update needs an active context; wrap the work in ContextScope#with` |
| `Middleware` | ConfigurationError | `scope must be a Mankai::Audit::ContextScope or a callable returning one` |
| `Provider` | ConfigurationError | `store is required: set config.store to :memory, a store, or a factory such as Mankai::Audit::SQL.store` |
| `Provider` | ConfigurationError | `store must be :memory, a store (responds to append) or a factory (responds to call), got <inspect>` |
| `Provider` | ConfigurationError | `notifications_key must be a String, Symbol, or nil, got <inspect>` |
| Test helpers | ConfigurationError | `audit test helpers need the memory store; set config.store = :memory in tests` |
| `query` | ArgumentError | `invalid limit: must be an Integer from 1 to 1000`, `invalid order: must be :asc or :desc`, `invalid from: must be a Time`, `invalid to: must be a Time` |
| `history` | ArgumentError | `history needs a target` |
| `verify` | ArgumentError | `invalid chain_key: must be a String or Integer` |
| Minitest helpers | ArgumentError | `a block is required` |
| `.with` / helpers | ArgumentError | `unknown event attribute: <key>` |

The Recorder section gives the constructor's validation order (the same as these rows).

### Values

String members in `Actor`, `Target`, and `Context` are copied and frozen (`str.dup.freeze`,
never freezing caller-owned strings in place). Only `Integer` is converted with `to_s` for
`id`/`tenant_id` (and `Symbol` with `to_s` for `type`); arbitrary objects are never coerced
with `.to_s` (`PRINCIPLES.md` #1, #4).

```ruby
Actor = Data.define(:type, :id) do
  def initialize(type:, id: nil)
    norm_type = type.is_a?(Symbol) ? type.to_s : type
    norm_id = id.is_a?(Integer) ? id.to_s : id
    super(
      type: norm_type.is_a?(String) ? norm_type.dup.freeze : norm_type,
      id: norm_id.is_a?(String) ? norm_id.dup.freeze : norm_id
    )
  end
end
Actor::SYSTEM = Actor.new(type: "system")
Target = Data.define(:type, :id)        # same initializer shape as Actor
Context = Data.define(:actor, :tenant_id, :request_id, :ip_address, :user_agent) do
  def initialize(actor: nil, tenant_id: nil, request_id: nil, ip_address: nil, user_agent: nil)
    norm_tenant = tenant_id.is_a?(Integer) ? tenant_id.to_s : tenant_id
    super(
      actor: Actor.resolve(actor),
      tenant_id: norm_tenant.is_a?(String) ? norm_tenant.dup.freeze : norm_tenant,
      request_id: request_id.is_a?(String) ? request_id.dup.freeze : request_id,
      ip_address: ip_address.is_a?(String) ? ip_address.dup.freeze : ip_address,
      user_agent: user_agent.is_a?(String) ? user_agent.dup.freeze : user_agent
    )
  end
end
Context::EMPTY = Context.new
Event = Data.define(:id, :occurred_at, :action, :actor_type, :actor_id, :target_type, :target_id,
  :tenant_id, :request_id, :ip_address, :user_agent, :changes, :metadata,
  :chain_key, :sequence, :prev_hash, :event_hash)
ChainRecord = Data.define(:id, :occurred_at, :action, :actor_type, :actor_id, :target_type,
  :target_id, :tenant_id, :request_id, :ip_address, :user_agent, :changes_json,
  :metadata_json, :chain_key, :sequence, :prev_hash, :event_hash)
  # occurred_at is the TIME_FORMAT String; changes_json is nil or text; metadata_json is text
ChainHead = Data.define(:chain_key, :sequence, :event_hash)
Checkpoint = Data.define(:chain_key, :purged_through_sequence, :last_event_hash, :purged_count,
  :before_time, :created_at)                       # times are UTC Time values
Page = Data.define(:events, :next_cursor)          # events is a frozen Array
VerificationFailure = Data.define(:chain_key, :sequence, :kind)  # kind: :missing_event,
  # :broken_link, :hash_mismatch or :head_mismatch
VerificationResult = Data.define(:chains_checked, :events_checked, :failures) do
  def initialize(chains_checked:, events_checked:, failures:)
    super(chains_checked:, events_checked:, failures: failures.dup.freeze)
  end
  def ok? = failures.empty?
end
PurgeResult = Data.define(:deleted_count, :checkpoints) do
  def initialize(deleted_count:, checkpoints:)
    super(deleted_count:, checkpoints: checkpoints.dup.freeze)
  end
end
Cursor = Data.define(:occurred_at, :id)   # occurred_at is the TIME_FORMAT String
```

Hash lookup in `Actor.resolve` and `Target.resolve` uses explicit `Hash#key?` checks (`h.key?(:type) ? h[:type] : h["type"]` and `h.key?(:id) ? h[:id] : h["id"]`, never `||`, so `false` cannot bypass validation per `PRINCIPLES.md` #17). `Actor.resolve(value)`: nil → nil; Actor → itself; Hash → `Actor.new(type:, id:)`; anything else raises `InvalidEventError, "invalid actor: expected a Mankai::Audit::Actor or a Hash with type and id, got <class>"`. `Target.resolve(value)`: nil → nil; Target → itself; Hash → like Actor; an object responding to both `audit_target_type` and `audit_target_id` → `Target.new(type: v.audit_target_type, id: v.audit_target_id)` (converting non-nil `audit_target_id` only if `String`/`Integer`, or `to_s` on `Symbol` type); an object responding to `id` → `Target.new(type: v.class.name&.split("::")&.last, id: v.id.nil? ? nil : v.id.to_s)` (an anonymous class gives a nil type, which then fails validation as `invalid target:`); else `InvalidEventError, "invalid target: <class> responds to neither id nor audit_target_type and audit_target_id"`. `Cursor.for(event)` builds a cursor from an event.

### Normalizer (private)

`Normalizer.new(redact_keys:, max_payload_bytes:).call(attributes) -> Hash` returns the event
fields with `changes_json` and `metadata_json`, or raises `InvalidEventError`. Order:

0. String UTF-8/NUL helper `normalize_string(str, field, allow_nul: false)`: if tagged ASCII-8BIT,
   `String.new(str, encoding: Encoding::UTF_8)`; else if not UTF-8, `str.encode(Encoding::UTF_8)`
   (rescuing `EncodingError` and raising `InvalidEventError` naming `field`); then require
   `valid_encoding?`, else raise naming `field` (`actor` for actor fields, `target` for target
   fields). Unless `allow_nul`, a String containing `"\u0000"` raises naming `field`, because
   PostgreSQL cannot store it; inside `changes`/`metadata` `\u0000` is allowed, since JSON escapes it.
1. `action`: `to_s` if Symbol; must be a String, then pass through step 0 (`allow_nul: false`),
   then match `/\A[a-z0-9_]+(\.[a-z0-9_]+)+\z/` and length ≤ 100.
2. `actor_type`/`actor_id`: from the resolved Actor; `actor_type` must be a non-empty String
   (step 0) ≤ 100, `actor_id` nil or non-empty String (step 0) ≤ 255.
3. `target_type`/`target_id`: both nil or both non-empty Strings (step 0, ≤ 100 and ≤ 255).
4. `tenant_id`: Integer → `to_s`; `""` → nil; otherwise must be a non-empty String (step 0) ≤ 255,
   not `GLOBAL_CHAIN`.
5. `request_id`: nil or `""` → nil; else must be a String (step 0) ≤ 255. `user_agent`: nil or
   `""` → nil; else must be a String (step 0), truncated with `[0, 1024]`.
6. `ip_address`: nil or `""` → nil; else must be a String (step 0); containing `/` or `%`, or
   anything raising `IPAddr::Error` or `TypeError` from `IPAddr.new`, raises (field `ip_address`);
   else `IPAddr.new(value).to_s`.
7. `changes`, then `metadata` (nil → `{}`; after that `metadata` must be a Hash, else raise naming
   `metadata`): walk the structure with a maximum nesting depth of `32` (exceeding depth 32,
   including cyclic Hashes/Arrays, raises `InvalidEventError` naming the field). For each Hash:
   keys must be String or Symbol (else raise), stringified, then passed through step 0
   (`allow_nul: true`), no duplicates after stringifying (else raise); a key whose String `casecmp?`
   any `redact_keys` entry gets `"[REDACTED]"` (in `changes`, a top-level redacted attribute gets
   `["[REDACTED]", "[REDACTED]"]`) and its value is not walked. Values convert in this order of
   checks: String (step 0, `allow_nul: true`), Integer, Float (`finite?` else raise),
   true/false/nil, Symbol → `name` (step 0, `allow_nul: true`), DateTime → `format_time(value.to_time)`,
   Time → `format_time`, Date → `strftime("%Y-%m-%d")`, BigDecimal (checked with
   `defined?(::BigDecimal) && value.is_a?(::BigDecimal)`, never `require "bigdecimal"`; must be
   `finite?`, else raise) → `to_s("F")`, Array → each element, Hash → recurse; anything else raises.
   `changes` must be a Hash whose values are 2-element Arrays, checked after redaction (a
   redacted top-level key is accepted whatever its value); `{}` → nil.
8. `changes_json` = `CanonicalJSON.generate(changes)` or nil; `metadata_json` =
   `CanonicalJSON.generate(metadata)`; each `bytesize` must be ≤ `max_payload_bytes`.
9. All Strings are copied and frozen (`String.new(str).freeze`); Hashes and Arrays are frozen
   recursively.

### CanonicalJSON and Hashing (private)

`CanonicalJSON.generate(value)`: Hash → keys sorted with `sort_by { |k, _| k.to_s }` (byte
order), recursively; Array → elements in order; then `JSON.generate` with no options.

`Hashing.document(record)` takes a `ChainRecord` and returns
`CanonicalJSON.generate({"action" => ..., "actor_id" => ..., "actor_type" => ..., "chain_key" => ...,
"changes" => record.changes_json, "id" => ..., "ip_address" => ..., "metadata" =>
record.metadata_json, "occurred_at" => record.occurred_at, "prev_hash" => ..., "request_id" => ...,
"sequence" => record.sequence, "target_id" => ..., "target_type" => ..., "tenant_id" => ...,
"user_agent" => ...})`. `Hashing.event_hash(record)` is `Digest::SHA256.hexdigest(document)`.

### Cursor encoding (private)

`Cursor#encode`: `JSON.generate({"v" => 1, "t" => occurred_at, "i" => id})`, then
`[json].pack("m0").tr("+/", "-_").delete("=")`. `Cursor.decode(string)`: must satisfy
`string.is_a?(String) && string.encoding.ascii_compatible? && string.valid_encoding?`, length
1 to 200 characters matching `/\A[A-Za-z0-9_-]+\z/`; re-pad with `=` to a multiple of 4,
`tr("-_", "+/")`, `unpack1("m0")`, `JSON.parse`; require a Hash with `v == 1`, `t` accepted by
`Mankai::Audit.parse_time`, and `i` a String with `EVENT_ID.valid?(i)`; any failure (including
exceptions from unpacking or parsing) returns nil.
No `base64` require (a bundled gem on Ruby 3.4).

### ContextScope

```ruby
scope = Mankai::Audit::ContextScope.new
scope.with(context_or_hash) { ... }  # => block value
scope.current                         # => Context (never nil)
scope.update(**attrs)                 # => Context
```

Uses one fixed fiber key `FIBER_KEY = :mankai_audit_contexts` storing an immutable Hash
`{scope_instance => Frame(context:, depth:)}` (where `Frame = Data.define(:context, :depth)` is a
private constant). `with(context_or_hash, &block)` raises `ArgumentError` unless a block is given
and `context_or_hash` is a `Context` or `Hash`; converts a `Hash` with `Context.new(**hash)`,
saves the previous `Fiber[FIBER_KEY]`, sets `Fiber[FIBER_KEY] = (prev || {}).merge(self => Frame.new(context:, depth: prev_depth + 1)).freeze`,
yields, and restores `Fiber[FIBER_KEY]` in `ensure`. `current` reads `(Fiber[FIBER_KEY]&.[](self)&.context) || Context::EMPTY`.
`update(**attrs)` raises `ConfigurationError` unless `prev_depth > 0`, then replaces this scope's
entry with `Frame.new(context: current.with(**attrs), depth: prev_depth)` inside a new frozen map
(`Data#with` runs the initializer, so `actor:` Hashes convert).

### Middleware

`Middleware.new(app, scope:, actor: nil, tenant: nil)` — completely Hanami-free and immutable
after `initialize` (zero post-init ivar mutation, reload-safe per `PRINCIPLES.md` #3, #10, #12).
`initialize` validates `scope` is either a `ContextScope` or responds to `:call` (raising
`ConfigurationError, "scope must be a Mankai::Audit::ContextScope or a callable returning one"`
otherwise), and freezes `self`.

`call(env)`:
1. Resolve `resolved_scope = @scope.is_a?(ContextScope) ? @scope : @scope.call`; validate
   `resolved_scope.is_a?(ContextScope)` (raising the same `ConfigurationError` otherwise).
2. Ensure `Rack::Request` is loaded via the exact `LoadError`-guarded require; build
   `request = Rack::Request.new(env)`.
3. Sanitize request values into context Hash `{request_id: env["HTTP_X_REQUEST_ID"], ip_address:
   request.ip, user_agent: env["HTTP_USER_AGENT"], actor: @actor&.call(env), tenant_id:
   @tenant&.call(env)}` and run `resolved_scope.with(context) { @app.call(env) }`.

Each request String: if tagged ASCII-8BIT it is first copied as `String.new(value, encoding: Encoding::UTF_8)`
(never `force_encoding`, since env values may be frozen); a String in any other non-UTF-8 encoding
is copied with `encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "?")`; every
String, UTF-8-tagged ones included, is then `scrub("?")`ed and has `\u0000` removed with
`delete("\u0000")`. Then: `request_id` longer than 255 characters becomes nil; `user_agent` is
cut to 1024 characters; `ip_address` becomes nil unless it passes Normalizer step 6 (a String with
no `/` or `%` that `IPAddr.new` parses, rescuing `IPAddr::Error` and `TypeError`); it is stored as
given and the normalizer canonicalizes it. A bad value from the `actor:` callable raises
`InvalidEventError` here, because `Context.new` runs `Actor.resolve`; other values are validated
at record time. A Rack body streamed after `call` returns runs outside the context (documented).

### Recorder

Constructor validation (in this order): `store` responds to `append query chain_heads
latest_checkpoint events_after purge`; `context` is a `ContextScope`; `redact_keys` is an Array
of Strings or Symbols (stored as frozen Strings); `max_payload_bytes` is an Integer > 0;
`retention_period` is nil or an Integer > 0; `clock` responds to `call`; `instrumenter`
responds to `instrument`. Readers: `store context redact_keys max_payload_bytes
retention_period clock instrumenter`.

`record(action:, actor: nil, target: nil, changes: nil, metadata: nil, tenant_id: nil)`:
1. Build the instrumentation payload only when `instrumenter` is not `Instrumenter::NULL` (zero
   payload allocation when uninstrumented); when instrumenting, initialize
   `{action: (action.is_a?(String) || action.is_a?(Symbol)) ? action.to_s : nil}` (never calling
   `.to_s` on arbitrary unvalidated objects) inside `instrumenter.instrument(:record, payload)`:
2. `ctx = context.current`; `actor = Actor.resolve(actor) || ctx.actor`, nil raises
   `InvalidEventError, "invalid actor: none given and the current context has none"`.
3. `target = Target.resolve(target)`; `tenant_id = (tenant_id.nil? || tenant_id == "") ? ctx.tenant_id : tenant_id`.
4. `fields = normalizer.call(...)` with the request fields from `ctx`.
5. `t = clock.call.getutc`; `occurred_at = Time.at(t.to_i, t.usec, :usec, in: "UTC").freeze`;
   `id = EVENT_ID.generate.freeze`.
6. Build an Event with chain fields nil; `stored = store.append(event, changes_json:
   fields[:changes_json], metadata_json: fields[:metadata_json])`; rescue
   `Mankai::Audit::Error` and re-raise; rescue other `StandardError => e` and
   `raise StoreError, "could not append audit event: #{e.class}: #{e.message}"`.
7. If `payload`, add `action id chain_key sequence actor_type actor_id target_type target_id tenant_id`;
   return `stored`.

`Event` has no JSON-text members, so the recorder passes the texts it computed in step 4 to
`append`; stores never generate JSON for hashing themselves.

`query(chain_key: nil, actor_type: nil, actor_id: nil, target_type: nil, target_id: nil,
tenant_id: nil, action: nil, from: nil, to: nil, order: :desc, limit: 100, cursor: nil)`:
validate `limit`, `order`, `from`, `to` (ArgumentError messages above);
unless `cursor.nil?` (never `if cursor`, so `cursor: false` is rejected rather than ignored),
decode `after = Cursor.decode(cursor)` and return `Failure(:invalid_cursor)` if `after.nil?`;
validate non-nil filters by type:
- `action`, `actor_type`, `target_type`: must be `String` or `Symbol` (converted via `to_s`), else
  `ArgumentError, "invalid <name>: must be a String or Symbol"`;
- `actor_id`, `target_id`, `tenant_id`, `chain_key`: must be `String` or `Integer` (converted via
  `to_s`), else `ArgumentError, "invalid <name>: must be a String or Integer"`;
format `from`/`to` as `format_time` Strings;
`rows = store.query(filters:, order:, limit: limit + 1, after:)`;
`events = rows.first(limit)`; `next_cursor = rows.size > limit ? Cursor.for(events.last).encode : nil`;
`Success(Page.new(events: events.freeze, next_cursor:))`.

`history(target, limit: 100, cursor: nil)`: nil target raises `ArgumentError, "history needs a target"`;
`t = Target.resolve(target)`; validate that both `t.type` (non-empty valid UTF-8 String ≤ 100, no
`\u0000`) and `t.id` (non-empty valid UTF-8 String ≤ 255, no `\u0000`) are present — raising
`InvalidEventError, "invalid target: type and id are required"` if either is nil, empty, or invalid
(so incomplete targets like `{type: "User", id: nil}` or `{}` can never broaden the query to return
unrelated events); then call `query(target_type: t.type, target_id: t.id, order: :asc, limit:, cursor:)`.

`verify(chain_key: nil)`: unless `chain_key.nil?`, validate that `chain_key` is a `String` or
`Integer` (raising `ArgumentError, "invalid chain_key: must be a String or Integer"` otherwise;
`Integer` is converted with `to_s`). Inside `instrument(:verify, {chain_key:})` (omitting payload
when `instrumenter.equal?(Instrumenter::NULL)`): `ChainVerifier.new(store).call(chain_key:)`, then
add `chains_checked`, `events_checked`, `failures: result.failures.size`.

`chain_heads`: `store.chain_heads.sort_by(&:chain_key)`.

`purge(before:)`: checks, in this order: `before` is a `Time` (else `ArgumentError, "invalid before:
must be a Time"`); `retention_period` is set (else `ConfigurationError`); read `now =
truncate(clock.call)` ONCE and reuse it for both `limit = now - retention_period` (`before <= limit`,
else `RetentionError`) and `store.purge(before: truncate(before), now: now)`, where `truncate(t)` is
`Time.at(t.getutc.to_i, t.getutc.usec, :usec, in: "UTC")`. Wrap the store call in
`instrument(:purge, {before:})` (omitting payload when uninstrumented); stores build the returned
Checkpoints from those values; add `deleted_count` and `checkpoints: result.checkpoints.size`.

Store errors in `query`, `history`, `verify`, `chain_heads` and `purge` are wrapped as the
table above says.

### ChainVerifier (private)

```
heads = store.chain_heads.sort_by(&:chain_key)
heads = heads.select { _1.chain_key == chain_key } unless chain_key.nil?
for each head:
  cp = store.latest_checkpoint(head.chain_key)
  expected_seq  = cp ? cp.purged_through_sequence + 1 : 1
  expected_prev = cp ? cp.last_event_hash : ZERO_HASH
  last_seq, last_hash = expected_seq - 1, expected_prev
  after = expected_seq - 1
  beyond, stop_chain, last_batch_size = nil, false, 0
  loop:
    batch = store.events_after(chain_key: head.chain_key, sequence: after, limit: 1000)
    last_batch_size = batch.size
    for record in batch:
      if record.sequence > head.sequence                    # appended after the heads were read
        beyond = record.sequence                            # stop reading THIS chain: leave the record
        stop_chain = true; break                            # loop and the batch loop, then do this
      end                                                   # chain's head check below
      if record.sequence != expected_seq
        fail(head.chain_key, expected_seq, :missing_event)  # link check skipped for this row
      elsif record.prev_hash != expected_prev
        fail(head.chain_key, record.sequence, :broken_link)
      end
      fail(head.chain_key, record.sequence, :hash_mismatch) if Hashing.event_hash(record) != record.event_hash
      expected_seq, expected_prev = record.sequence + 1, record.event_hash
      last_seq, last_hash = record.sequence, record.event_hash
      events_checked += 1
    after = batch.last.sequence unless batch.empty?
    break if stop_chain || batch.size < 1000 || after >= head.sequence
  if beyond.nil? && last_seq == head.sequence && last_batch_size == 1000
    # When head.sequence lands on an exact batch boundary (e.g. 1000, 2000), probe 1 row past
    # head.sequence so a forged trailing row with a stale head cannot hide behind the boundary.
    extra = store.events_after(chain_key: head.chain_key, sequence: head.sequence, limit: 1)
    beyond = extra.first.sequence unless extra.empty?
  end
  fail(head.chain_key, head.sequence, :head_mismatch) if head.sequence != last_seq || head.event_hash != last_hash
  if beyond                                                 # a row exists past the snapshot head:
    current = store.chain_heads.find { _1.chain_key == head.chain_key }
    fail(head.chain_key, beyond, :head_mismatch) if current.nil? || current.sequence < beyond
  end                                                       # (an insert that skipped the head)
```

### Instrumenter (private)

Immutable after `initialize` (`PRINCIPLES.md` #3, #11): `PREFIX = "mankai.audit"`,
`EVENTS = %i[record verify purge].freeze`, and `Instrumenter::NULL` (which yields `nil` directly
with zero payload allocation). When given a non-nil `notifications` bus, `#initialize` registers all
three `:"mankai.audit.<event>"` names up front. `#instrument(event, payload = nil)` measures
elapsed time with `Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond)`, yields `payload`,
rescues `StandardError` ONLY (never `Exception`, satisfying `Lint/RescueException`), and tracks
`block_error` strictly around `yield(payload)` so exceptions raised by a subscriber are never
double-published. On block error, publishes `payload.merge(exception: block_error, time: elapsed)`
(rescuing `StandardError` around the error publish so the original `block_error` always propagates).

### Store contract (`store.rb`) and Memory store

`Mankai::Audit::Store` is a documentation module listing:

| Method | Returns |
|---|---|
| `append(event, changes_json:, metadata_json:)` | the stored Event (frozen, chain fields set) |
| `query(filters:, order:, limit:, after:)` | Array<Event> |
| `chain_heads` | Array<ChainHead> sorted by chain_key |
| `latest_checkpoint(chain_key)` | Checkpoint or nil |
| `events_after(chain_key:, sequence:, limit:)` | Array<ChainRecord>, ascending by sequence |
| `purge(before:, now:)` | PurgeResult |

`filters` keys: `chain_key actor_type actor_id target_type target_id tenant_id action from to`,
with String values (`from`/`to` are `TIME_FORMAT` Strings; `action` may end in `.*`).

`Stores::Memory` keeps `@records` (Array<ChainRecord>), `@events` (Array<Event>, same order),
`@heads` (Hash chain_key => ChainHead) and `@checkpoints` (Array<Checkpoint>) under one Mutex
and never yields while holding the lock (`PRINCIPLES.md` #3). `append`: inside the lock, build the
chain fields exactly as the SQL store does, compute the hash from the ChainRecord, store both,
update the head. `query`: filter `@events` (time and cursor comparisons on `format_time` Strings,
then `id`), sort, slice. `events_after`: filter by `chain_key` and `sequence > s`, sort ascending
by `sequence`, slice `limit`. `purge`: per chain in `chain_key` order, same rules as SQL.
`events` returns `@events.dup.freeze`; `clear` empties all four. Document that `Stores::Memory` is
in-process only and cannot join or roll back with SQL transactions.

### Provider source

Follows `PRINCIPLES.md` #9 and `Mankai/ProviderLifecycle` (`prepare`, retry-safe `start`, `stop`
with `ensure` cleanup):

```ruby
class ProviderSource < Dry::System::Provider::Source
  BUILT_IN_STORES = {memory: -> { Stores::Memory.new }}.freeze
  setting :store, default: nil
  setting :redact_keys, default: DEFAULT_REDACT_KEYS
  setting :max_payload_bytes, default: DEFAULT_MAX_PAYLOAD_BYTES
  setting :retention_period, default: nil
  setting :notifications_key, default: "notifications"
  setting :clock, default: -> { Time.now }

  def prepare
    key = validate_notifications_key!(config.notifications_key)
    @instrumenter = Instrumenter.new(target[key]) if key && target.key?(key)
  end

  def start
    key = validate_notifications_key!(config.notifications_key)
    @store, @owns_store = build_store       # name/factory => owns; object => not owned
    instrumenter = @instrumenter || (key && target.key?(key) ? Instrumenter.new(target[key]) : Instrumenter::NULL)
    scope = ContextScope.new
    recorder = Recorder.new(store: @store, context: scope, redact_keys: config.redact_keys,
      max_payload_bytes: config.max_payload_bytes, retention_period: config.retention_period,
      clock: config.clock, instrumenter:)
    register "recorder", recorder
    register "store", @store
    register "context", scope
  rescue StandardError
    close_owned_store
    raise
  end

  def stop
    close_owned_store
  ensure
    @instrumenter = nil
  end
end
```

`prepare` registers `mankai.audit.{record,verify,purge}` on the notifications bus when already
available in `target` (and deliberately does NOT cache `Instrumenter::NULL` if `notifications`
registers later, so `start` still picks it up). `close_owned_store` calls
`@store.close if @owns_store && @store.respond_to?(:close)` and resets `@store = nil; @owns_store = false`
in `ensure`, making `start` retry-safe and `stop` idempotent.

`build_store`: nil → the "store is required" error; a Symbol or String → `BUILT_IN_STORES`
lookup (unknown → the "store must be" error); responds to `append` → used as is; responds to
`call` → `value.call(target)`; else the "store must be" error. App usage:

```ruby
# config/providers/audit.rb
require "mankai/audit"
require "mankai/audit/sql"

Hanami.app.register_provider(:audit, namespace: true, from: :mankai_audit, source: :audit) do
  configure do |config|
    config.store = Hanami.env?(:test) ? :memory : Mankai::Audit::SQL.store
    config.retention_period = 7 * 365 * 86_400
  end
end
```

```ruby
# config/app.rb (with optional mankai-tenancy tenant resolver; Hanami-free lazy scope callable)
config.middleware.use Mankai::Audit::Middleware,
  scope: -> { Hanami.app["audit.context"] },
  tenant: ->(env) { env["mankai.tenant"]&.id }
```

When using `mankai-auth`, authenticate in an action (or before-callback) and update the active
context with the verified principal instead of reading raw session hashes:

```ruby
# app/action.rb
include Deps[auth_current: "auth.current", audit_context: "audit.context"]

before :set_audit_actor

def set_audit_actor(request, response)
  principal = auth_current.call(request, response).value_or(nil)
  audit_context.update(actor: {type: "Account", id: principal.account_id}) if principal
end
```

### CLI (`cli.rb`)

Modelled on `Mankai::Jobs::CLI`: `Mankai::Audit::CLI.installers` returns a thread-safe
`InstallerRegistry` instance stored in `private_constant :INSTALLERS` (guarded by a `Mutex`,
implementing `register(name, callable)`, `[](name)`, `[]=(name, callable)`, `fetch(name)`,
`delete(name)`, `keys`, with zero class ivars or mutable top-level collections — satisfying
`Mankai/NoClassState` and `Mankai/FrozenConstantCollections`). The `Output` module provides both `output` (normal output)
and `error_output` (preferring `err` / `stderr` on Hanami CLI commands when present, falling back
to `$stderr`, for Hanami 3.0 and 3.1 compatibility), and `ProviderOption` adds
`option :provider, default: "audit"`. Commands subclass `Hanami::CLI::Commands::App::Command`.
Normal output goes through `output.puts`; the unknown-backend line and every rescued error message
go through `error_output.puts`; a non-zero exit is `exit(1)` after printing. `Verify`, `Purge` and
`Heads` each start with `require "hanami/prepare"` and `Hanami.app.start(provider.to_sym)`, then
use `Hanami.app["#{provider}.recorder"]`. Failure lines print `kind.to_s`. dry-cli shows option
`table_prefix` as `--table-prefix`. Every command rescues `Mankai::Audit::Error` and (only when
`defined?(::Sequel::DatabaseError)`) `::Sequel::DatabaseError`, prints the message to `error_output`,
and exits 1.

| Registered as | Class | Options | Behavior |
|---|---|---|---|
| `audit install` | `Install` | `backend` (default `"sql"`), `table_prefix`, `gateway` | `installers.fetch(backend.to_sym)`; calls `installer.call(root: app.root, out: output, **{table_prefix:, gateway:}.compact)` |
| `audit verify` | `Verify` | `provider`, `chain` | `require "hanami/prepare"`; `Hanami.app.start(provider.to_sym)`; prints failures then the summary to `output` |
| `audit purge` | `Purge` | `provider`, `before` | `before = options[:before] ? Time.iso8601(before) : recorder.clock.call.getutc - recorder.retention_period` (nil retention: print `retention_period is not set`, exit 1); `Time.iso8601` errors print the `--before` message |
| `audit heads` | `Heads` | `provider` | `output.puts JSON.generate(heads.map { {"chain_key" => _1.chain_key, "sequence" => _1.sequence, "event_hash" => _1.event_hash} })` |

Registration, at the end of `cli.rb`:

```ruby
Hanami::CLI.register "audit" do |prefix|
  prefix.register "install", Mankai::Audit::CLI::Install
  prefix.register "verify", Mankai::Audit::CLI::Verify
  prefix.register "purge", Mankai::Audit::CLI::Purge
  prefix.register "heads", Mankai::Audit::CLI::Heads
end
```

### Test helpers (`testing.rb`)

`module Mankai::Audit::Testing` and `module Mankai::Audit::Testing::Assertions` BOTH define
`audit_store` (defaulting to `::Hanami.app["audit.store"]` when `defined?(::Hanami)` and
`::Hanami.respond_to?(:app)`, else raising `ConfigurationError, "audit test helpers need a store;
override audit_store or boot Hanami"`), so Minitest test classes that include only
`Testing::Assertions` work out of the box without also including `Testing`.

`Testing#record_audit_event(action)` converts Symbol `action` with `to_s` and returns a
`RecordAuditEvent` matcher (`supports_block_expectations`, `with(**attrs)`, `matches?`,
`does_not_match?`, `failure_message`, `failure_message_when_negated`; `does_not_match?` evaluates
the block once via the same capture path and negates the predicate, never invoking the block twice).
`Testing::Assertions` provides `assert_audit_event_recorded` and `refute_audit_event_recorded`
(each calls `assert`/`refute` with the message and returns the block's value). Both use
`Testing::Expectation`: it checks `audit_store.respond_to?(:events)`, records
`before = store.events.size`, yields, takes `store.events.drop(before)`, and matches. Message:
`expected block to record audit event "<action>"<with>, but recorded: [<actions joined by ", " or none>]`;
`<with>` is ` with {` + `attrs.map { |k, v| "#{k}: #{v.inspect}" }.join(", ")` + `}` when attrs
are given (not `Hash#inspect`, which differs between Ruby 3.3 and 3.4). Negated:
`expected block not to record audit event "<action>"<with>, but it did`. Unknown attribute keys
raise `ArgumentError`. Typical setup: `config.include Mankai::Audit::Testing` (or scoped by
metadata in apps) and `config.before { audit_store.clear }`.

Two framework-native store contract suites are provided (`PRINCIPLES.md` #16):
- `testing/store_examples.rb` defines `RSpec.shared_examples "a mankai-audit store"` (RSpec).
- `testing/store_contract.rb` defines `module Mankai::Audit::Testing::StoreContract` (Minitest
  contract module; zero RSpec dependency; host test class defines `#store` returning a fresh empty
  store per test).

Both contract suites use a fake clock with `call` (returns the current time, then adds
`Rational(1, 1_000_000)` second) and `advance(seconds)`, and a recorder built on `store` with
`retention_period: 60`; every purge test calls `clock.advance(120)` before purging. Covered
behaviors: append and chain fields; chain keys; two chains; gapless sequences (single thread);
every filter; exact case; action prefix; time range; order; limit; 250-event pagination; cursor
position; invalid cursor (including `cursor: false`); history (including incomplete-target
rejection); `chain_key` filter; `chain_heads` order; `latest_checkpoint`; `events_after` batches;
verify on an untouched log, an unknown chain, 1000-event exact-boundary probe, and 2500 events;
purge partial, checkpoint content, verify after purge, append after a full purge, nothing old
enough. Tampering and `clear` are tested per store, not in the shared contracts.

### Diff (`diff.rb`)

`diff.rb` defines `module Diff` (`@api private`) with `def self.call(before, after, only:, except:)`;
`lib/mankai/audit.rb` defines `def self.diff(before, after, only: nil, except: nil) =
Diff.call(before, after, only:, except:)`. Non-nil `before`/`after` that do not respond to `:to_h`
raise `ArgumentError, "invalid before/after: must be nil or respond to to_h"`; non-nil
`only:`/`except:` must be an `Enumerable` of Strings or Symbols (else `ArgumentError`). `to_h`
objects are converted with `to_h`; keys stringified with `to_s`; `only`/`except` compared as
Strings; result sorted with `sort.to_h`.

## mankai-audit-sql

### `Mankai::Audit::SQL`

`SQL.store(gateway: "db.gateway", table_prefix: "audit_", logger_key: "logger")` →
`->(container) { Store.new(db: database(gateway, container), table_prefix:, logger: resolve_logger(logger_key, container)) }`.
`SQL.database(gateway, container)` resolves like `Mankai::Cache::SQL.database`; `resolve_logger`
returns `container[logger_key]` when `logger_key` is non-nil and `container.key?(logger_key)`, else
`nil`. `Store#initialize` calls `SQL.warn_about_sqlite_locking(db, logger:)`, which warns at most
once per Database object using `private_constant :WARNED_DATABASES` (`ObjectSpace::WeakMap.new`)
guarded by `private_constant :WARN_MUTEX` (`Mutex.new`) — zero class ivars (`Mankai/NoClassState`).
When emitting, it calls `logger.warn(msg)` if `logger.respond_to?(:warn)`, otherwise
`$stderr.write("#{msg}\n")` (never `Kernel#warn`, satisfying `Mankai/NoKernelWarn`), with message:
`[mankai-audit] SQLite connections hold Ruby's global lock while waiting for a database lock,
stalling other threads. Add after_connect: ->(conn) { conn.busy_handler_timeout = 5000 } to the
database's connection options (see the mankai-audit-sql README).`

### Store (`store.rb`)

`Store.new(db:, table_prefix: "audit_", logger: nil)` validates the database type and prefix and
builds `Tables.new(table_prefix)` with `events`, `heads`, `checkpoints` (Symbols). Because
`SQL::Store` borrows the app's Sequel database (`PRINCIPLES.md` #9), it MUST NOT define `#close`.

**Trilogy UTF-8 normalization (critical for MySQL/MariaDB):** In `trilogy` (verified on 2.13.3),
columns whose MySQL/MariaDB collation ID is `>= 256` — including `utf8mb4_0900_bin` (309) and
`utf8mb4_nopad_bin` (1070) — are returned as `Encoding::BINARY` Strings rather than `Encoding::UTF_8`.
Every String read back from Sequel rows in `Store` (`append`, `query`, `events_after`,
`chain_heads`, `latest_checkpoint`, `purge`) MUST pass through a private helper
`normalize_utf8(value)` (`return nil if value.nil?; value.encoding == Encoding::UTF_8 ? value : String.new(value, encoding: Encoding::UTF_8)`)
before constructing `Event`, `ChainRecord`, `ChainHead`, or `Checkpoint` values or hashing. Without
this, non-ASCII UTF-8 payloads break `JSON.parse` / `Encoding::CompatibilityError` and diverge from
the UTF-8 hash document on `verify`.

Methods:

- **append(event, changes_json:, metadata_json:)** inside `db.transaction`:
  1. `chain_key = event.tenant_id || GLOBAL_CHAIN`; `now = Mankai::Audit.format_time(event.occurred_at)`.
  2. Insert the head if missing: PostgreSQL/SQLite `db[heads].insert_conflict(target: :chain_key).insert(row)`;
     MySQL/MariaDB `db[heads].on_duplicate_key_update(chain_key: Sequel[:chain_key]).insert(row)`
     (explicit column assignment avoids deprecated `VALUES(chain_key)` on MySQL 8.0.20+/9.x/26.x
     while taking an exclusive lock on an existing row; `INSERT IGNORE` would take a shared lock
     and deadlock concurrent appends); row `{chain_key:, sequence: 0, event_hash: ZERO_HASH,
     updated_at: now}`.
  3. `head = db[heads].where(chain_key:)` with `.for_update` except on SQLite, `.first`. Normalize
     `head[:event_hash]` via `normalize_utf8`.
  4. Build a ChainRecord with `sequence: head[:sequence] + 1`, `prev_hash: normalize_utf8(head[:event_hash])`,
     `occurred_at: now`, the texts, and `event_hash: Hashing.event_hash(record)`.
  5. Insert the event row (every ChainRecord member except `changes_json`/`metadata_json`, which
     go to columns `changes`/`metadata`).
  6. `db[heads].where(chain_key:).update(sequence:, event_hash:, updated_at: now)`.
  7. Return `event.with(chain_key:, sequence:, prev_hash:, event_hash:)` with those Strings frozen.
  Every Event a store returns (append or query) has every member frozen, Hashes deeply.
- **query**: equality filters with `where`; `action` ending `.*` →
  `prefix = action.delete_suffix("*")` and `where(Sequel.function(:substr, :action, 1, prefix.length) => prefix)`
  (exact on every database; SQLite's `LIKE` ignores case); `from` → `occurred_at >= from`; `to` →
  `occurred_at < to`; `after` for `:desc`: `(occurred_at < t) OR (occurred_at = t AND id < i)`,
  for `:asc` with `>`; order `occurred_at`, `id` in the direction; `limit`. Rows normalize every
  String with `normalize_utf8`, then map to Events (`JSON.parse` the texts, `parse_time` the time,
  deep freeze).
- **events_after**: `where(chain_key:).where { sequence > s }.order(:sequence).limit(n)`, normalize
  every String with `normalize_utf8`, and map to ChainRecords without parsing JSON.
- **chain_heads**: all head rows → normalize Strings → ChainHeads, `sort_by(&:chain_key)`.
- **latest_checkpoint**: `where(chain_key:).reverse(:purged_through_sequence, :id).first` →
  normalize Strings → Checkpoint (times parsed). Ordering by `:purged_through_sequence` then `:id`
  descending breaks ties deterministically.
- **purge(before:, now:)**: raise if `db.in_transaction?`; `cutoff_time = format_time(before)`;
  for each head in `chain_key` order, `db.transaction`: `cutoff = events.where(chain_key:).where
  { occurred_at < cutoff_time }.max(:sequence)`, skip if nil; read `last_hash` (normalized via
  `normalize_utf8`) of that row; `count` of rows `sequence <= cutoff`; insert the checkpoint (times
  formatted); enable deletes; `deleted = db[events].where(chain_key:).where { sequence <= cutoff }.delete`;
  accumulate `deleted_count += deleted`; restore triggers/session var. Enabling: PostgreSQL
  `db.run("SET LOCAL mankai_audit.allow_purge = 'on'")`; MySQL `db.run("SET @mankai_audit_allow_purge = 1")`
  and `db.run("SET @mankai_audit_allow_purge = NULL")` in an `ensure` inside the transaction
  block; SQLite `db.run(Triggers.sqlite_drop_events_delete(prefix))` before and
  `db.run(Triggers.sqlite_create_events_delete(prefix))` in an `ensure` after the delete. Because
  `audit_maintainer` holds `SELECT`-only on `audit_chain_heads` (for least-privilege tamper
  resistance), `purge` does not lock `audit_chain_heads` and MUST NOT run concurrently with another
  `purge` process or with `verify` (documented in the README and `audit/integrity`).

### Tables

The template body, rendered with `p = table_prefix`:

```ruby
<%= migration_dsl %>.migration do
  up do
    mysql_collation = (database_type == :mysql && mariadb?) ? "utf8mb4_nopad_bin" : "utf8mb4_0900_bin"
    exact = {postgres: {collate: :C}, mysql: {collate: mysql_collation}}.fetch(database_type, {})
    table = database_type == :mysql ? {charset: "utf8mb4", collate: mysql_collation} : {}
    text = database_type == :mysql ? "mediumtext" : "text"

    create_table? :<%= p %>events, **table do
      String :id, size: 30, primary_key: true, **exact
      String :chain_key, size: 255, null: false, **exact
      Bignum :sequence, null: false
      String :prev_hash, size: 64, fixed: true, null: false, **exact
      String :event_hash, size: 64, fixed: true, null: false, **exact
      String :occurred_at, size: 27, fixed: true, null: false, **exact
      String :action, size: 100, null: false, **exact
      String :actor_type, size: 100, null: false, **exact
      String :actor_id, size: 255, **exact
      String :target_type, size: 100, **exact
      String :target_id, size: 255, **exact
      String :tenant_id, size: 255, **exact
      String :request_id, size: 255, **exact
      String :ip_address, size: 45, **exact
      String :user_agent, size: 1024, **exact
      column :changes, text, **exact
      column :metadata, text, null: false, **exact

      index [:chain_key, :sequence], unique: true, name: :<%= p %>events_chain_sequence_idx
      index :event_hash, unique: true, name: :<%= p %>events_event_hash_idx
      index [:occurred_at, :id], name: :<%= p %>events_occurred_at_idx
      index [:target_type, :target_id, :occurred_at, :id], name: :<%= p %>events_target_idx
      index [:actor_type, :actor_id, :occurred_at, :id], name: :<%= p %>events_actor_idx
      index [:tenant_id, :occurred_at, :id], name: :<%= p %>events_tenant_idx
      index [:action, :occurred_at], name: :<%= p %>events_action_idx
    end

    create_table? :<%= p %>chain_heads, **table do
      String :chain_key, size: 255, primary_key: true, **exact
      Bignum :sequence, null: false
      String :event_hash, size: 64, fixed: true, null: false, **exact
      String :updated_at, size: 27, fixed: true, null: false, **exact
    end

    create_table? :<%= p %>checkpoints, **table do
      primary_key :id, type: :Bignum
      String :chain_key, size: 255, null: false, **exact
      Bignum :purged_through_sequence, null: false
      String :last_event_hash, size: 64, fixed: true, null: false, **exact
      Bignum :purged_count, null: false
      String :before_time, size: 27, fixed: true, null: false, **exact
      String :created_at, size: 27, fixed: true, null: false, **exact
      index [:chain_key, :purged_through_sequence], name: :<%= p %>checkpoints_chain_idx
    end

    <%= triggers %>
  end

  down do
    raise Sequel::Error, "mankai-audit-sql refuses to drop audit tables; drop them by hand if " \
      "you mean to destroy the audit log"
  end
end
```

`<%= triggers %>` renders, for each of the three dialects, a `when` branch of
`case database_type` whose body is one `run <<~SQL ... SQL` per statement from
`Triggers.statements(dialect, p)`, so the generated file contains literal SQL.

### Triggers (`triggers.rb`)

`Triggers.statements(:postgres | :mysql | :sqlite, prefix)` returns Arrays of single
statements (MySQL's client runs one statement per call): 17 for PostgreSQL (the function plus a
DROP and a CREATE per trigger), 10 for MySQL, 5 for SQLite. With `P` = prefix:

PostgreSQL:
```sql
CREATE OR REPLACE FUNCTION Preject_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'DELETE' AND TG_ARGV[0] = 'purgeable'
     AND current_setting('mankai_audit.allow_purge', true) = 'on' THEN
    RETURN OLD;
  END IF;
  RAISE EXCEPTION 'mankai-audit: % on % is not allowed (append-only table)', TG_OP, TG_TABLE_NAME
    USING ERRCODE = '42501';
END;
$$
```
then, for each (name, timing, table, level, argument) in
`events_reject_update UPDATE events ROW strict`, `events_reject_delete DELETE events ROW purgeable`,
`events_reject_truncate TRUNCATE events STATEMENT strict`,
`checkpoints_reject_update UPDATE checkpoints ROW strict`,
`checkpoints_reject_delete DELETE checkpoints ROW strict`,
`checkpoints_reject_truncate TRUNCATE checkpoints STATEMENT strict`,
`chain_heads_reject_delete DELETE chain_heads ROW strict`,
`chain_heads_reject_truncate TRUNCATE chain_heads STATEMENT strict`, two statements:
`DROP TRIGGER IF EXISTS P<name> ON P<table>` and
`CREATE TRIGGER P<name> BEFORE <timing> ON P<table> FOR EACH <level> EXECUTE FUNCTION Preject_mutation('<argument>')`.

MySQL and MariaDB, for `events_reject_update` (UPDATE on events), `checkpoints_reject_update`,
`checkpoints_reject_delete` and `chain_heads_reject_delete`, `DROP TRIGGER IF EXISTS P<name>` and
`CREATE TRIGGER P<name> BEFORE <timing> ON P<table> FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'mankai-audit: <timing> on P<table> is not allowed (append-only table)'`;
and for `events_reject_delete`: `DROP TRIGGER IF EXISTS Pevents_reject_delete`, then
`CREATE TRIGGER Pevents_reject_delete BEFORE DELETE ON Pevents FOR EACH ROW BEGIN IF @mankai_audit_allow_purge IS NULL OR @mankai_audit_allow_purge <> 1 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'mankai-audit: DELETE on Pevents is not allowed (append-only table)'; END IF; END`.

SQLite, for the same five triggers:
`CREATE TRIGGER IF NOT EXISTS P<name> BEFORE <timing> ON P<table> BEGIN SELECT RAISE(ABORT, 'mankai-audit: <timing> on P<table> is not allowed (append-only table)'); END`.
`Triggers.sqlite_drop_events_delete(P)` is `DROP TRIGGER IF EXISTS Pevents_reject_delete` and
`sqlite_create_events_delete(P)` is that trigger's CREATE statement.

### Migration (`migration.rb`)

Modelled on `Mankai::Cache::SQL::Migration` with `NAME = "create_mankai_audit_tables"`,
`TEMPLATE = templates/create_mankai_audit_tables.rb.erb`, and
`ALLOWED_DSLS = %w[ROM::SQL Sequel].freeze`:
- **Input validation (`PRINCIPLES.md` #17):** `render`, `install`, and `apply` validate
  `table_prefix` (`is_a?(String) && encoding.ascii_compatible? && valid_encoding? && match?(/\A[a-z][a-z0-9_]{0,29}\z/)`,
  else `ConfigurationError` starting `table_prefix must`); `render` validates `migration_dsl`
  against `ALLOWED_DSLS` (else `ConfigurationError`); `install` validates non-nil `gateway` against
  `/\A[a-z_][a-z0-9_]*\z/` (else `ConfigurationError`, mapping `"default"` to `"migrate"` and any
  other name to `"#{gateway}_migrate"`), writing nothing on failure.
- **`apply(db, direction = :up, table_prefix: "audit_")`:** Pure-Ruby Sequel DDL + `Triggers.statements`
  execution (zero `eval`/`instance_eval` of rendered ERB strings — satisfying `Mankai/NoUnsafeEval`).
  `direction == :down` raises the same `Sequel::Error` as the rendered template.
- **`render(table_prefix: "audit_", migration_dsl: "ROM::SQL")`** and
  **`install(root:, out:, table_prefix: "audit_", gateway: nil, now: Time.now.utc)`** produce the
  ERB migration file and CLI output specified in `audit-sql/migration`.

### Diagnostics (`diagnostics.rb` & `hanami_diagnostics.rb`)

Follows `PRINCIPLES.md` #20 (same pattern as `mankai-jobs-sql`, `mankai-cache-sql`, `mankai-sockets-sql`,
and `mankai-workflows-sql`):
- `lib/mankai/audit/sql/diagnostics.rb` defines `Mankai::Audit::SQL::Diagnostics` matching missing
  table errors for `<prefix>events`, `<prefix>chain_heads`, and `<prefix>checkpoints` across SQLite,
  PostgreSQL, MySQL, and MariaDB, formatting an actionable remediation hint pointing to
  `bundle exec hanami audit install` and `bundle exec hanami db migrate`.
- `lib/mankai/audit/sql/hanami_diagnostics.rb` (Zeitwerk-ignored, required when
  `defined?(Hanami::Diagnostics)`) registers the diagnostic matcher with `Hanami::Diagnostics`.

### Database roles

Documented in the mankai-audit-sql README section "Harden the database".

PostgreSQL (replace role names as needed):
```sql
REVOKE ALL ON audit_events, audit_checkpoints, audit_chain_heads FROM PUBLIC;
GRANT SELECT, INSERT ON audit_events TO app_user;
GRANT SELECT ON audit_checkpoints TO app_user;
GRANT SELECT, INSERT, UPDATE ON audit_chain_heads TO app_user;
GRANT SELECT, INSERT, DELETE ON audit_events TO audit_maintainer;
GRANT SELECT, INSERT ON audit_checkpoints TO audit_maintainer;
GRANT USAGE ON SEQUENCE audit_checkpoints_id_seq TO audit_maintainer;
GRANT SELECT ON audit_chain_heads TO audit_maintainer;
```

MySQL and MariaDB (`app` is the database):
```sql
GRANT SELECT, INSERT ON app.audit_events TO 'app_user'@'%';
GRANT SELECT ON app.audit_checkpoints TO 'app_user'@'%';
GRANT SELECT, INSERT, UPDATE ON app.audit_chain_heads TO 'app_user'@'%';
GRANT SELECT, INSERT, DELETE ON app.audit_events TO 'audit_maintainer'@'%';
GRANT SELECT, INSERT ON app.audit_checkpoints TO 'audit_maintainer'@'%';
GRANT SELECT ON app.audit_chain_heads TO 'audit_maintainer'@'%';
```
Neither role may hold `DROP` (which `TRUNCATE` needs on MySQL) or `TRIGGER`. Run migrations as the
table owner. Run `hanami audit purge` with a `DATABASE_URL` for `audit_maintainer` (one purge
process at a time, never concurrently with `verify`). On MySQL with binary logging, creating
triggers needs `SUPER` or `log_bin_trust_function_creators=1` for the migration user.

## Hash chain test vectors

Both events are in chain `acme`. `spec/unit/mankai/audit/hashing_spec.rb` must reproduce them.

Event 1: `id` `aud_01m97z4a80cvee2qxk7qncpq03`, `chain_key` `acme`, `sequence` 1, `prev_hash`
`ZERO_HASH`, `occurred_at` `2026-12-17T15:04:05.123456Z`, `action` `user.updated`, `actor_type`
`User`, `actor_id` `42`, `target_type` `User`, `target_id` `7`, `tenant_id` `acme`, `request_id`
`req-abc123`, `ip_address` `203.0.113.9`, `user_agent` `Mozilla/5.0`, `changes_json`
`{"name":["Jane","Janet"],"password":["[REDACTED]","[REDACTED]"]}`, `metadata_json`
`{"reason":"typo fix","source":"admin_panel"}`.

Document 1:
```
{"action":"user.updated","actor_id":"42","actor_type":"User","chain_key":"acme","changes":"{\"name\":[\"Jane\",\"Janet\"],\"password\":[\"[REDACTED]\",\"[REDACTED]\"]}","id":"aud_01m97z4a80cvee2qxk7qncpq03","ip_address":"203.0.113.9","metadata":"{\"reason\":\"typo fix\",\"source\":\"admin_panel\"}","occurred_at":"2026-12-17T15:04:05.123456Z","prev_hash":"0000000000000000000000000000000000000000000000000000000000000000","request_id":"req-abc123","sequence":1,"target_id":"7","target_type":"User","tenant_id":"acme","user_agent":"Mozilla/5.0"}
```
Hash 1: `920681089c83c52d73a8c87491f8bfb8668bbde622e37aec80950f53fec37299`

Event 2: as event 1 except `id` `aud_01m97z4a81cvee2qxk7qncpq04`, `sequence` 2, `prev_hash` hash 1,
`occurred_at` `2026-12-17T15:04:06.000000Z`, `action` `auth.login_failed`, `actor_type` `system`,
`actor_id`, `target_type`, `target_id`, `request_id`, `ip_address`, `user_agent` and
`changes_json` nil, `metadata_json` `{}`.

Document 2:
```
{"action":"auth.login_failed","actor_id":null,"actor_type":"system","chain_key":"acme","changes":null,"id":"aud_01m97z4a81cvee2qxk7qncpq04","ip_address":null,"metadata":"{}","occurred_at":"2026-12-17T15:04:06.000000Z","prev_hash":"920681089c83c52d73a8c87491f8bfb8668bbde622e37aec80950f53fec37299","request_id":null,"sequence":2,"target_id":null,"target_type":null,"tenant_id":"acme","user_agent":null}
```
Hash 2: `1eb3b31ab1e9f9fcf5cde69572a35cb9c30c394f615751273af2109c8d7aa359`

## Testing strategy

- Each gem has its own suite, run from its directory or with `make test/audit` /
  `make test/audit-sql`, following the existing gems' `spec_helper`, `support/` and `.rspec`.
- mankai-audit-sql's `spec/support/database.rb` is modelled on mankai-cache-sql's: SQLite per-PID
  temp file by default, `DATABASE_URL` for others, busy handler on SQLite, `fractional_seconds`
  not needed. It applies `Migration.apply(DB)` once and empties tables between examples with the
  tamper helper below (plain `DELETE` is rejected by the triggers).
- Tamper and cleanup helper (`spec/support/helpers.rb`): PostgreSQL runs
  `ALTER TABLE <t> DISABLE TRIGGER USER` / `ENABLE TRIGGER USER` around the block; MySQL and
  SQLite drop the affected triggers and recreate them from `Triggers.statements` afterwards.
- Reading database errors: the raised class is any `Sequel::DatabaseError`. On PostgreSQL the
  SQLSTATE is `error.wrapped_exception.result.error_field(PG::Result::PG_DIAG_SQLSTATE)`; on
  MySQL and MariaDB (the repo uses trilogy) assert `error.wrapped_exception.error_code == 1644`
  (ER_SIGNAL_EXCEPTION, from `SIGNAL SQLSTATE '45000'`); the text is `error.message`, which
  contains the trigger message on every database.
- Before `Migration.apply(DB)`, the SQL spec setup drops the three tables (and on PostgreSQL runs
  `DROP FUNCTION IF EXISTS <prefix>reject_mutation() CASCADE`) for every prefix the suite uses
  (`audit_` and `compliance_`), so a reused `DATABASE_URL` starts clean, as mankai-cache-sql does.
- CLI specs (the root bundle has no hanami-cli): stub `Hanami::CLI` first, then
  `stub_const` `Hanami::CLI::Commands::App::Command` (in the other order the second stub replaces
  `Hanami::CLI` and drops `Commands`) as a class with `self.option(name, **)`, `self.desc(text)`,
  `#app` (a double with `root`), `#out`, and `#err` (so `error_output` is verified directly), and
  `Hanami::CLI` as a module whose `register(name) { |prefix| }` records calls; then
  `load` `lib/mankai/audit/cli.rb`. Spec setup also: (a) prepends `spec/support/load_path` with
  `$LOAD_PATH.unshift` (never append, so a globally installed `hanami` gem cannot shadow the stub;
  removed in `after`), holding an empty `hanami/prepare.rb`, so `require "hanami/prepare"` succeeds;
  (b) defines `Hanami.app` with `Hanami.define_singleton_method(:app) { fake_app }`, where
  `fake_app` is a plain object (not a verified double) responding to `start(name)`, `[](key)`
  (returning a Recorder on a memory store for `"audit.recorder"`) and `root`; (c) after each
  example runs `Mankai::Audit.send(:remove_const, :CLI) if Mankai::Audit.const_defined?(:CLI, false)`
  (add `spec/integration/cli_spec.rb` to `RSpec/RemoveConst` exclusions if needed by RuboCop),
  so the next `load` defines fresh classes and never hits a superclass mismatch; (d) registers a
  fake installer with `Mankai::Audit::CLI.installers[:sql] = ->(root:, out:, **) { out.puts "Created #{root}/x.rb" }`
  for the install scenarios. The real `CLI.installers[:sql]` hook gets one spec in mankai-audit-sql
  that stubs the same constants, loads `cli.rb`, then loads the hook from `sql.rb`. Stubs are
  removed after each example, so later specs (such as `Testing::Assertions` without Hanami) see
  `Hanami` undefined. `hanami audit --help` is checked in the demo app.
- Minitest assertions and `Testing::StoreContract` (minitest is not in the root bundle) are tested
  with a plain host class that includes `Testing::Assertions` / `Testing::StoreContract` and
  implements minimal `assert`, `refute`, and `assert_equal` helpers, verifying zero RSpec coupling.
- Non-ASCII UTF-8 payloads (e.g. `"café 日本語 🚀"` in `metadata`, `changes`, `actor_id`, `tenant_id`,
  and `user_agent`) MUST be round-tripped through `append`, `query`, and `verify` on every database,
  specifically catching `trilogy`'s `Encoding::BINARY` behavior on `utf8mb4_0900_bin`/`utf8mb4_nopad_bin`.
- Boundary tampering: test a 1000-event chain with a forged 1001st row appended behind a stale head
  (verifying `ChainVerifier` runs the 1-row boundary probe and reports `:head_mismatch`).
- The MySQL/MariaDB concurrency test runs at least 3 threads appending to an existing chain.
- Clocks in specs advance by `Rational(1, 1_000_000)` or more per call, so `occurred_at` is never tied unless a test
  wants ties; ULIDs from one process are monotonic, so ties still order by creation.
- Unsupported databases are tested with `Sequel.mock(host: :oracle)`.
- Specs that change the process time zone set `ENV["TZ"] = "America/New_York"` around the
  example to prove round trips don't depend on it.
- Integration specs for the provider, middleware, loading (`spec/integration/loading_spec.rb`), and
  CLI follow `gems/mankai-jobs/spec/integration` (a minimal app built in the spec, no demo app).

## Risks / Trade-offs

- [The head-row lock serializes audited writes per tenant until commit] → chains are per tenant;
  docs say to keep audited transactions short.
- [Recording raises when the store fails, so audit outages block business writes] → intended:
  an unaudited change is worse than a failed one for audit's purpose; documented.
- [Purge deletes are enabled by a session setting anyone can set] → the app role has no DELETE
  grant; deletions without a checkpoint are caught by verify.
- [MySQL can't stop TRUNCATE with triggers] → grants: no `DROP` privilege.
- [A superuser can rewrite every row and head] → export heads to write-once storage.
- [Text columns can't be searched inside] → put queryable data in the dedicated columns.
- [SQLite has one writer] → documented as development and small-app use, like the other gems.

## Migration Plan

New gems; no app migrates from an earlier version. Release `mankai-audit` 0.1.0 before
`mankai-audit-sql` 0.1.0 (AGENTS.md: core before SQL; ensure `mankai-id` is released first if not
yet published on RubyGems). Rollback for an app: remove the provider and Gemfile lines; tables stay,
because the migration's `down` refuses to drop them.


