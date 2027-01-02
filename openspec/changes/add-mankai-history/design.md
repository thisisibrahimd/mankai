# Design

## Context

See `proposal.md` for motivation and scope. `mankai-history` and `mankai-history-sql` follow the
same core-gem + SQL-adapter split and `PRINCIPLES.md` invariants as the other Mankai gem pairs:
explicit container-injected services, immutable `Data.define` values, `Dry::Monads::Result` for
expected domain outcomes, zero Hanami runtime dependency in the core gem, zero ORM callbacks or
monkey patches, thread-safe components, lazy fork-safe boot, 100% Sequel DSL (zero `Sequel.lit`
interpolation), and full 4-database matrix support (SQLite, PostgreSQL, MySQL 8+, MariaDB).

`mankai-history` is intentionally separate from `mankai-audit`:
- `mankai-audit` stores tamper-evident, hash-chained security/compliance action logs with append-only
  DB triggers and non-reversible migrations.
- `mankai-history` stores product-facing record revisions: full normalized snapshots, structured
  attribute diffs, point-in-time reconstruction (`at`), secret-safe restoration (`RestorePlan`),
  logical multi-record change groups (`transaction_id`), and lossless per-item pruning (`prune`).

Apps that need both compose them cleanly inside the same `db.transaction` or via
`mankai.history.record` notifications — neither gem depends on the other.

## Goals / Non-Goals

**Goals:**
- Explicit, deterministic record version history for any Hanami/ROM or plain-Ruby application.
- O(1) version lookup, O(1) point-in-time reconstruction, O(1) cross-version diffing, and lossless
  pruning (deleting v1..v50 never breaks reconstructing or diffing v51..v70).
- Secret-safe restoration: redacted fields (including top-level attributes containing nested
  redactions at any depth, inside Hashes or Arrays) are tracked in `redacted_fields` and omitted
  from `RestorePlan#attributes`, so `"[REDACTED]"` placeholders can never overwrite real secrets on
  restore/undo.
- Atomic, gapless per-item version numbering that shares the caller's SQL transaction and never
  resets after pruning.
- Fail-closed multi-tenant isolation (`scope_key = tenant_id.nil? ? GLOBAL_SCOPE : tenant_id`)
  composable with `mankai-tenancy` and optional PostgreSQL RLS.
- Identical query, ordering, case-sensitivity, and UTF-8 round-trip semantics across SQLite,
  PostgreSQL, MySQL 8+, and MariaDB.

**Non-Goals:**
- Automatic ORM lifecycle callbacks, monkey patching of ROM/Sequel relations, or implicit global
  `current_user` accessors (`PRINCIPLES.md` #1, #2, #14).
- Cryptographic hash chaining or append-only mutation triggers (that is `mankai-audit`).
- Full-text search inside serialized JSON `state`/`changes`/`metadata` blobs.
- Automatic execution of database writes during `restore_attributes` / `undo_attributes`: the gem
  computes a verified `RestorePlan` (pure data), and the application's own repository/operation
  performs the business write (applying domain validations, authorization, and `record_restore`).
- Diffing binary blobs or arbitrary non-JSON Ruby objects.

## Decisions

### D1. Full normalized snapshot + structured diff per version

Every non-destroy version (`create`, `update`, `restore`) stores both its full post-event
normalized `state` (`Hash<String, JSONValue>`) and its `changes` (`Hash<String, [before, after]>`).
`destroy` versions store `state: nil` and `changes` computed from `before → {}` (mapping every
tracked non-nil attribute to `[before_value, nil]`, omitting `nil → nil` pairs consistently across
all operations).

*Rationale:* Full snapshots make `fetch`, `at(item, time:)`, `diff(item, from:, to:)`, and
`restore_attributes` O(1) indexed queries and make `prune(before:)` / `prune(keep_last:)` 100%
lossless without replaying or rewriting remaining rows.

*Alternative considered:* Storing reverse/forward deltas only with periodic checkpoints. Rejected
because pruning requires rewriting or retaining checkpoint anchors, point-in-time reconstruction
requires linear replay, and schema/redaction evolution becomes brittle.

### D2. Dedicated `<prefix>item_heads` table for atomic sequencing & monotonic version survival

`mankai-history-sql` uses two tables: `<prefix>versions` and `<prefix>item_heads`
(`PRIMARY KEY (scope_key, item_type, item_id)`). Every write acquires and locks the item's head row
inside `db.transaction`, validates `expected_version` (if given, without inserting phantom rows when
`expected_version > 0`), increments `current_version`, and inserts the version row.

*Rationale:* Locking `item_heads` serializes concurrent writes to the *same* item (including the
first version `version = 1`, when no row exists in `versions` yet), never blocks writes to other
items, participates in the caller's transaction rollback, and keeps `current_version` strictly
monotonic even if every historical row of an item is pruned.

*Alternative considered:* `SELECT MAX(version)` on `versions` + retry on unique constraint
violation. Rejected because PostgreSQL aborts the entire enclosing business transaction on a unique
violation (unless wrapped in savepoints), and pruning the newest version would cause version numbers
to reset and collide with previously pruned version numbers.

### D3. Explicit `RestorePlan` omitting redacted fields

Redaction runs per top-level attribute and recursively inside nested Hashes and Arrays at any depth.
Whenever a top-level attribute matches `redact` OR contains a nested redacted key anywhere inside
its Hash/Array subtree, its top-level name is recorded in `Version#redacted_fields` (sorted unique
`Array<String>`). `restore_attributes` and `undo_attributes` return `Success(RestorePlan)` where
`attributes` omits every key in `version.redacted_fields` and exposes them in
`skipped_redacted_fields`.

*Rationale:* Prevents the classic restoration vulnerability where restoring a historical version
overwrites a live `password_digest`, `api_key`, or nested webhook token with the literal string
`"[REDACTED]"`. Callers never have to remember to strip redacted keys manually.

### D4. Fail-closed tenant scoping (`scope_key`)

Every version and item head is scoped by `scope_key = resolved_tenant_id.nil? ? GLOBAL_SCOPE :
resolved_tenant_id` (`GLOBAL_SCOPE = "__global__"`). Every fallback uses explicit `.nil?` checks
(never `||`, so `false` can never bypass validation per `PRINCIPLES.md` #17). Empty String `""` and
`"__global__"` are rejected as `tenant_id` values so an empty request parameter can never silently
escape into `"__global__"`. Cross-tenant operator queries and prunes require explicit
`all_tenants: true` (rejected if combined with `tenant_id:`).

### D5. Explicit `Dry::Monads::Result` outcomes vs. typed errors

Expected domain outcomes return `Dry::Monads::Result`:
- `Success(version)` / `Success(nil)` (when `skip_unchanged` skips a no-op update) /
  `Failure(:version_conflict)` on recording methods.
- `Success(version)` / `Failure(:not_found)` on `fetch`, `latest`, `at`.
- `Success(diff)` / `Failure(:not_found)` on `diff`.
- `Success(plan)` / `Failure(:not_found)` / `Failure(:destroyed)` / `Failure(:cannot_undo)` on
  `restore_attributes` and `undo_attributes`.
- `Success(page)` / `Failure(:invalid_cursor)` on `versions`, `transaction_versions`, `query`.
- `Success(prune_result)` on `prune`.

Invalid configuration (`ConfigurationError`), invalid version payloads (`InvalidVersionError`),
store failures (`StoreError`), and invalid Ruby method arguments (`ArgumentError`) raise immediately
so enclosing business transactions roll back cleanly.

### D6. Two typed keyset cursors (`"ver"` and `"ts"`) with zero `base64` gem dependency

`versions(item)` orders by `version` and uses cursor `{"k" => "ver", "n" => version}`.
`query(...)` and `transaction_versions(...)` order by `(created_at, id)` and use cursor
`{"k" => "ts", "t" => format_time(created_at), "i" => id}`. Both encode/decode compact JSON using
Ruby core `Array#pack("m0")` / `String#unpack1("m0")` with URL-safe alphabet translation
(`+/` ↔ `-_`, unpadded) and strict `/\A[A-Za-z0-9_-]+\z/` validation — avoiding a `base64` runtime
dependency on Ruby 3.4/4.0 (`PRINCIPLES.md` #18). Passing the wrong cursor kind, whitespace, `=`
padding, extra keys, or any non-String (including `false`) returns `Failure(:invalid_cursor)`
without touching the store. Ruby argument validation (`limit`, `order`, `item`, `all_tenants`, etc.)
runs *before* cursor decoding so `ArgumentError` is never masked by `Failure(:invalid_cursor)`.

### D7. Portable 27-character UTC timestamps & exact binary collations

Timestamps are stored as 27-char fixed UTC Strings (`TIME_FORMAT = "%Y-%m-%dT%H:%M:%S.%6NZ"`),
eliminating MySQL/MariaDB fractional-second truncation, timezone drift, and SQLite text-vs-integer
discrepancies. String columns use `collate: :C` on PostgreSQL, `utf8mb4_0900_bin` on MySQL 8+, and
`utf8mb4_nopad_bin` on MariaDB (via `mariadb?`), with mandatory `normalize_utf8` on every String
read from Sequel rows because `trilogy` returns `Encoding::BINARY` for collation IDs >= 256.

### D8. Group-by-item `prune` with AND semantics & `preserve_latest: true`

When both `before:` and `keep_last:` are given to `prune`, only versions matching BOTH (`created_at
< before` AND outside the newest `keep_last` versions) are deleted — the safer least-destructive
semantics ("delete old versions while always keeping at least the last N"). Operators wanting the
union run two `prune` calls. `preserve_latest: true` (default) protects the newest remaining version
of each item unless `preserve_latest: false` is explicitly passed. SQL deletion iterates
`<prefix>item_heads` in keyset batches using `Sequel.expr([:scope_key, :item_type, :item_id]) > [...]`
and deletes directly per item with bound parameters — zero subqueries on the target table (avoiding
MySQL Error 1093) and zero `Sequel.lit`.

## Gem Layout

### `gems/mankai-history`

Gemspec (`mankai-history.gemspec`): Ruby `>= 3.3`, runtime deps `dry-monads (~> 1.6)`,
`dry-system (~> 1.1)`, `mankai-id (~> 0.1)`, `zeitwerk (~> 2.6)` (zero `base64`, `dry-configurable`,
`hanami`, or `sequel` runtime dependency). `spec.files` packages `lib/**/*`,
`mankai-history.gemspec`, `LICENSE`, `README.md`, `CHANGELOG.md`.

```
gems/mankai-history/
  mankai-history.gemspec
  LICENSE / README.md / CHANGELOG.md / .rspec / .rubocop.yml / .changie.yaml
  .changes/header.tpl.md  .changes/unreleased/.gitkeep
  lib/
    mankai-history.rb
    mankai/
      history.rb
      history/
        version.rb              # VERSION = "0.1.0" (Zeitwerk-ignored)
        errors.rb               # Error hierarchy (Zeitwerk-ignored)
        values.rb               # Actor, Item, Context, TypePolicy, Version, Diff, RestorePlan,
                                # Page, PruneResult, Cursor (Zeitwerk-ignored, required manually)
        time_format.rb          # format_time / parse_time helpers
        canonical_json.rb       # Deterministic sorted-key JSON serialization (@api private)
        policy_registry.rb      # Immutable per-item_type policy lookup
        diff_builder.rb         # Pure Mankai::History.diff & Version-to-Version Diff builder
        normalizer.rb           # Normalization, redaction tracking, UTF-8/NUL, size & depth guards
        context_scope.rb        # Fiber[:mankai_history_contexts] immutable Hash scoping
        middleware.rb           # Hanami-free immutable Rack 3 middleware
        recorder.rb             # Main service component (record_*, versions, fetch, latest, at,
                                # diff, restore_attributes, undo_attributes, transaction_versions,
                                # query, prune)
        instrumenter.rb         # dry-monitor notifications wrapper + NULL
        store.rb                # Store contract documentation module
        stores/
          memory.rb             # Thread-safe in-memory store (single Mutex)
        provider_source.rb      # Dry::System::Provider::Source (:history in :mankai_history)
        cli.rb                  # Hanami CLI commands (Zeitwerk-ignored, loaded only if CLI present)
        testing.rb              # RSpec matcher + Minitest assertions (Zeitwerk-ignored)
        testing/
          store_examples.rb     # RSpec shared examples (Zeitwerk-ignored)
          store_contract.rb     # Minitest store contract module (Zeitwerk-ignored)
```

Zeitwerk ignores: `version.rb`, `errors.rb`, `values.rb`, `cli.rb`, `testing.rb`, `testing/`.
At require time, `lib/mankai/history.rb` requires `version.rb`, `errors.rb`, `values.rb`, sets up
and calls `gem_loader.setup`, registers `ProviderSource` via
`Dry::System.register_provider_source(:history, group: :mankai_history, source: ProviderSource)`,
and requires `cli.rb` ONLY if `defined?(::Hanami::CLI::Commands::App::Command)`.

### `gems/mankai-history-sql`

Gemspec (`mankai-history-sql.gemspec`): Ruby `>= 3.3`, runtime deps `dry-monads (~> 1.6)`,
`mankai-history (~> 0.1.0)`, `sequel (~> 5.70)`, `zeitwerk (~> 2.6)`. Sets
`spec.metadata["hanami_diagnostics"] = "lib/mankai/history/sql/hanami_diagnostics.rb"`.
`spec.files` packages `lib/**/*`, `mankai-history-sql.gemspec`, `LICENSE`, `README.md`,
`CHANGELOG.md`.

```
gems/mankai-history-sql/
  mankai-history-sql.gemspec
  LICENSE / README.md / CHANGELOG.md / .rspec / .rubocop.yml / .changie.yaml
  .changes/header.tpl.md  .changes/unreleased/.gitkeep
  lib/
    mankai-history-sql.rb
    mankai/
      history/
        sql.rb                  # SQL.store, SQL.database, warn_about_sqlite_locking, CLI hook
        sql/
          version.rb            # VERSION = "0.1.0" (Zeitwerk-ignored)
          tables.rb             # Validated table names (versions, item_heads)
          store.rb              # 4-database Sequel Store (no #close!)
          migration.rb          # render, install, pure-Ruby apply (zero eval)
          diagnostics.rb        # Diagnostics::MissingTables
          hanami_diagnostics.rb # Hanami::Diagnostics registration (Zeitwerk-ignored)
          templates/
            create_mankai_history_tables.rb.erb  # (Zeitwerk-ignored)
```

Zeitwerk ignores: `version.rb`, `hanami_diagnostics.rb`, `templates/`.
At require time, `lib/mankai/history/sql.rb` sets up `gem_loader.setup` and, if
`defined?(::Mankai::History::CLI)`, registers
`Mankai::History::CLI.installers[:sql] = ->(root:, out:, **opts) { Migration.install(root:, out:, **opts) }`.

## `mankai-history` Component Specifications

### Constants & Time Helpers (`mankai/history.rb`, `time_format.rb`)

- `VERSION_ID = Mankai::ID::IdType.new(prefix: "ver")` (`\Aver_[0-9a-hjkmnp-tv-z]{26}\z`)
- `TRANSACTION_ID = Mankai::ID::IdType.new(prefix: "htx")` (`\Ahtx_[0-9a-hjkmnp-tv-z]{26}\z`)
- `GLOBAL_SCOPE = "__global__"`
- `TIME_FORMAT = "%Y-%m-%dT%H:%M:%S.%6NZ"`
- `TIME_PATTERN = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z\z/`
- `EVENTS = %w[create update destroy restore].freeze`
- `DEFAULT_IGNORED_KEYS = %w[updated_at lock_version].freeze`
- `DEFAULT_REDACT_KEYS = %w[password password_confirmation password_digest token access_token refresh_token secret api_key private_key otp].freeze`
- `DEFAULT_MAX_PAYLOAD_BYTES = 262_144`
- `MAX_NESTING_DEPTH = 32`
- `REDACTED = "[REDACTED]"`
- `truncate_time(time)`: converts `Time` to UTC and truncates to whole microseconds
  (`Time.at(utc.to_i, utc.usec, :usec, in: "UTC").freeze`, `nsec % 1000 == 0`).
- `format_time(time)`: validates `time.is_a?(Time)` (else `ArgumentError, "invalid time: must be a
  Time"`), formats `truncate_time(time)` with `TIME_FORMAT`.
- `parse_time(str)`: requires `str.is_a?(String) && str.encoding.ascii_compatible? &&
  str.valid_encoding? && str.match?(TIME_PATTERN)`, parses with `Time.iso8601(str).getutc`, and
  verifies round-trip `format_time(t) == str`; raises `ArgumentError, "invalid time: #{str.inspect}"`
  otherwise.

### Error Hierarchy (`errors.rb`)

All gem errors inherit from `Mankai::History::Error < StandardError`:
- `Mankai::History::ConfigurationError < Error`
- `Mankai::History::InvalidVersionError < Error`
- `Mankai::History::StoreError < Error`

Exact error conditions and messages:

| Source | Class | Message |
|---|---|---|
| `Recorder.new` | `ConfigurationError` | `store must respond to <missing methods joined by ", ">` |
| `Recorder.new` | `ConfigurationError` | `context must be a Mankai::History::ContextScope` |
| `Recorder.new` | `ConfigurationError` | `policies must be a Hash mapping String or Symbol item_type to TypePolicy or Hash` |
| `Recorder.new` | `ConfigurationError` | `default_except must be an Array of Strings or Symbols, got <inspect>` |
| `Recorder.new` | `ConfigurationError` | `default_redact_keys must be an Array of Strings or Symbols, got <inspect>` |
| `Recorder.new` | `ConfigurationError` | `skip_unchanged must be true or false, got <inspect>` |
| `Recorder.new` | `ConfigurationError` | `max_payload_bytes must be a positive Integer, got <inspect>` |
| `Recorder.new` | `ConfigurationError` | `clock must respond to call` |
| `Recorder.new` | `ConfigurationError` | `instrumenter must respond to instrument` |
| `ProviderSource` | `ConfigurationError` | `store is required: set config.store to :memory, a store, or a factory such as Mankai::History::SQL.store` |
| `ProviderSource` | `ConfigurationError` | `store must be :memory, a store (responds to append), or a factory (responds to call), got <inspect>` |
| `ProviderSource` | `ConfigurationError` | `notifications_key must be a non-empty String, Symbol, or nil, got <inspect>` |
| `ContextScope#update` | `ConfigurationError` | `update needs an active context; wrap the work in ContextScope#with` |
| `Middleware` | `ConfigurationError` | `scope must be a Mankai::History::ContextScope or a callable returning one` |
| `record_*` store error | `StoreError` | `could not append history version: <class>: <message>` (original as `cause`) |
| other store errors | `StoreError` | `history store failed: <class>: <message>` (original as `cause`) |
| `SQL.database` | `ConfigurationError` | `gateway must be a container key String, ROM gateway, or Sequel::Database, got <inspect>` |
| `SQL::Store` | `ConfigurationError` | `unsupported database <type>; supported: postgres, mysql, sqlite` |
| `SQL::Store` / `Migration` | `ConfigurationError` | `table_prefix must match /\A[a-z][a-z0-9_]{0,29}\z/, got <inspect>` |
| `SQL::Store#prune` | `ConfigurationError` | `prune must not run inside a transaction` |
| `Migration.render` | `ConfigurationError` | `migration_dsl must be one of ROM::SQL, Sequel, got <inspect>` |
| `Migration.install` | `ConfigurationError` | `gateway must match /\A[a-z_][a-z0-9_]*\z/, got <inspect>` |
| Test helpers | `ConfigurationError` | `history test helpers need the memory store; set config.store = :memory in tests` |
| Write-path bad item/state/tenant/fields | `InvalidVersionError` | `invalid <field>: <reason>` |
| Read/query/prune/diff bad Ruby args & `tenant_id` | `ArgumentError` | `invalid <arg>: <reason>` |

### Value Objects (`values.rb`)

String members are copied and frozen (`String.new(str).freeze`, never freezing caller-owned strings
in place). Only `Integer` is converted with `to_s` for `id`/`tenant_id` (and `Symbol` with `to_s`
for `type`); arbitrary objects are never coerced with `.to_s` (`PRINCIPLES.md` #1, #4). Hash
lookups in `Actor.resolve` and `Item.resolve` use explicit `Hash#key?` checks (never `||`), detect
Symbol/String key collisions (`{type: "A", "type" => "B"}`), and reject unknown keys
(`InvalidVersionError`).

```ruby
Actor = Data.define(:type, :id) do
  def initialize(type:, id: nil)
    norm_type = type.is_a?(Symbol) ? type.to_s : type
    norm_id = id.is_a?(Integer) ? id.to_s : id
    super(
      type: norm_type.is_a?(String) ? String.new(norm_type).freeze : norm_type,
      id: norm_id.is_a?(String) ? String.new(norm_id).freeze : norm_id
    )
  end
end
Actor::SYSTEM = Actor.new(type: "system", id: nil)

Item = Data.define(:type, :id) do
  def initialize(type:, id:)
    norm_type = type.is_a?(Symbol) ? type.to_s : type
    norm_id = id.is_a?(Integer) ? id.to_s : id
    super(
      type: norm_type.is_a?(String) ? String.new(norm_type).freeze : norm_type,
      id: norm_id.is_a?(String) ? String.new(norm_id).freeze : norm_id
    )
  end
end

Context = Data.define(:actor, :tenant_id, :request_id, :transaction_id, :reason, :metadata) do
  def initialize(actor: nil, tenant_id: nil, request_id: nil, transaction_id: nil, reason: nil, metadata: nil)
    unless metadata.nil? || metadata.is_a?(Hash)
      raise InvalidVersionError, "invalid metadata: must be a Hash or nil, got #{metadata.class}"
    end
    norm_tenant = tenant_id.is_a?(Integer) ? tenant_id.to_s : tenant_id
    super(
      actor: Actor.resolve(actor),
      tenant_id: norm_tenant.is_a?(String) ? String.new(norm_tenant).freeze : norm_tenant,
      request_id: request_id.is_a?(String) ? String.new(request_id).freeze : request_id,
      transaction_id: transaction_id.is_a?(String) ? String.new(transaction_id).freeze : transaction_id,
      reason: reason.is_a?(String) ? String.new(reason).freeze : reason,
      metadata: metadata.nil? ? nil : deep_copy_freeze(metadata)
    )
  end
end
Context::EMPTY = Context.new

TypePolicy = Data.define(:only, :except, :redact, :skip_unchanged) do
  def initialize(only: nil, except: DEFAULT_IGNORED_KEYS, redact: DEFAULT_REDACT_KEYS, skip_unchanged: true)
    super(only:, except:, redact:, skip_unchanged:)
  end
end

Version = Data.define(
  :id, :item_type, :item_id, :version, :event, :tenant_id,
  :state, :changes, :redacted_fields,
  :actor_type, :actor_id, :reason, :request_id, :transaction_id,
  :metadata, :restored_from_version, :created_at
) do
  def destroyed? = event == "destroy"
end
# Invariants on every stored/returned Version:
# - version: positive Integer (passed as nil to Store#append before assignment)
# - metadata: deeply frozen Hash (never nil; defaults to {}.freeze)
# - created_at: UTC Time truncated to whole microseconds (nsec % 1000 == 0)

Diff = Data.define(
  :item_type, :item_id, :from_version, :to_version,
  :changes, :added, :removed, :changed, :redacted_fields
) do
  def empty? = changes.empty?
end

RestorePlan = Data.define(:item_type, :item_id, :source_version, :attributes, :skipped_redacted_fields)
Page = Data.define(:versions, :next_cursor)
PruneResult = Data.define(:deleted_count, :items_affected)
Cursor = Data.define(:kind, :version, :created_at, :id)
# Cursor shapes:
# - kind: :ver => version: positive Integer, created_at: nil, id: nil
# - kind: :ts  => version: nil, created_at: 27-char TIME_FORMAT String, id: ver_ ULID String
```

`deep_copy_freeze` in `Context#initialize` recursively copies and freezes `Hash`, `Array`, and
`String` values with an active-ancestor cycle guard (raising `InvalidVersionError` on cycles or
depth > 32), never freezing caller-owned objects in place.

`Actor.resolve(value)`:
- `nil` → `nil`.
- `Actor` → validates `type` (non-empty valid UTF-8 String ≤ 100, no `\u0000`) and `id` (`nil` or
  `""` normalized to `nil`, else valid UTF-8 String ≤ 255, no `\u0000`); returns normalized frozen
  `Actor`.
- `Hash` → allowed keys ONLY `:type`, `"type"`, `:id`, `"id"`; rejects unknown keys and
  Symbol/String collisions (`InvalidVersionError`); `:type`/`"type"` must be present; builds and
  validates `Actor`.
- Anything else (including `false`) → raises `InvalidVersionError, "invalid actor: expected
  Mankai::History::Actor or Hash with type and id, got <class>"`.

`Item.resolve(value)`:
- `Item` → validates `type` and `id` (never skips validation on pre-constructed `Item.new(type: "",
  id: nil)`!).
- `Hash` → allowed keys ONLY `:type`, `"type"`, `:id`, `"id"`; rejects unknown keys and
  Symbol/String collisions (`InvalidVersionError`); builds and validates `Item`.
- Object responding to both `history_item_type` and `history_item_id` → builds and validates
  `Item.new(type: v.history_item_type, id: v.history_item_id)`.
- Object responding to `id` → builds and validates `Item.new(type: v.class.name&.split("::")&.last,
  id: v.id)`.
- `nil` or anything else → raises `InvalidVersionError, "invalid item: expected
  Mankai::History::Item, Hash with type and id, or object responding to id, got <class>"`.
- Both `item.type` (non-empty valid UTF-8 String ≤ 100, no `\u0000`) and `item.id` (non-empty valid
  UTF-8 String ≤ 255, no `\u0000`) are ALWAYS required — incomplete items like `{type: "Doc",
  id: nil}` or `Item.new(type: "", id: "1")` raise `InvalidVersionError, "invalid item: type and id
  are required"`.

### Policies & Diff Builder (`policy_registry.rb`, `diff_builder.rb`)

`PolicyRegistry` is immutable after `initialize`:
- Takes `policies: {}`, `default_except: DEFAULT_IGNORED_KEYS`,
  `default_redact_keys: DEFAULT_REDACT_KEYS`, `skip_unchanged: true`.
- Validates every `policies` key is a non-empty valid UTF-8 String or Symbol (≤ 100 chars, no NUL)
  with zero duplicates after stringification (`{"Doc" => ..., :Doc => ...}` raises
  `ConfigurationError`).
- Accepts either a `TypePolicy` (validated and normalized!) or a `Hash` with allowed keys `:only`,
  `:except`, `:redact`, `:skip_unchanged` (unknown keys raise `ConfigurationError`).
- When a Hash omits `:except`, `:redact`, or `:skip_unchanged`, it inherits the recorder's defaults
  (explicit `except: []` or `redact: []` overrides to empty).
- Validation: `only` is `nil` or Array of valid non-empty Strings/Symbols; `except` and `redact`
  are Arrays of valid non-empty Strings/Symbols; `skip_unchanged` is `true` or `false`. All Arrays
  are stringified, UTF-8-normalized, copied, and frozen.

**Strict Hash-like input conversion helper (shared by `Mankai::History.diff` and `Normalizer`):**
- Reject `Array` and `Enumerator` explicitly (even though Ruby defines `Array#to_h` /
  `Enumerator#to_h`!), require `obj.respond_to?(:to_h)` and `converted = obj.to_h;
  converted.is_a?(Hash)`, and rescue `TypeError`. Raises `ArgumentError` in `Mankai::History.diff`
  and `InvalidVersionError` in `Recorder#record_*`.

`Mankai::History.diff(before, after, only: nil, except: nil)` (pure helper):
- `before` and `after` must be `nil` (treated as `{}`) or pass the strict Hash-like check above
  (else `ArgumentError, "invalid before/after: must be nil or a Hash/to_h object"`).
- `only:` and `except:` must be `nil` or an `Enumerable` of Strings/Symbols (else `ArgumentError`).
- Every top-level key MUST be a `String` or `Symbol` (non-String/Symbol keys like `1` raise
  `ArgumentError`), stringified and checked for collisions (`ArgumentError`), filtered by `only`
  then `except`, returning a sorted `Hash<String, [before_val, after_val]>` for every key where
  `before_val != after_val` (missing side is `nil`).

`DiffBuilder.between_versions(from_ver, to_ver)` (used by `Recorder#diff`):
- Treats `from_ver.state || {}` as `from_hash` and `to_ver.state || {}` as `to_hash`.
- Iterates `(from_hash.keys | to_hash.keys).sort`:
  - Skips if `from_hash[k] == to_hash[k]`.
  - Records `changes[k] = [from_hash[k], to_hash[k]]`.
  - Classifies `k` into strictly pairwise-disjoint arrays: `added << k` if `!from_hash.key?(k)`,
    `removed << k` if `!to_hash.key?(k)`, else `changed << k`.
- `redacted_fields = (from_ver.redacted_fields | to_ver.redacted_fields).sort.freeze`.
- Returns a deeply frozen `Diff`.

### Normalizer, CanonicalJSON & Redaction (`normalizer.rb`, `canonical_json.rb`)

`CanonicalJSON.generate(value)` (`@api private`) recursively sorts Hash keys in UTF-8 byte order
(preserving Array order) and serializes with `JSON.generate` (compact UTF-8, non-ASCII unescaped).

`Normalizer` is immutable after `initialize(max_payload_bytes:)`. All String fields pass through
`normalize_string(str, field, allow_nul: false)`:
- If `ASCII-8BIT`: `String.new(str, encoding: Encoding::UTF_8)`; else if not UTF-8:
  `str.encode(Encoding::UTF_8)` (rescuing `EncodingError` → `InvalidVersionError`).
- Must satisfy `valid_encoding?`, and unless `allow_nul`, must not contain `"\u0000"` (inside JSON
  `state`/`changes`/`metadata`, `\u0000` is allowed since JSON escapes it).

Field rules:
1. `item`: resolved & validated complete `Item` (`type` ≤ 100, `id` ≤ 255, non-empty, no NUL).
2. `actor`: optional (`explicit.nil? ? ctx.actor : explicit`, resolved via `Actor.resolve`). When
   nil, `actor_type: nil, actor_id: nil`.
3. `tenant_id`: `explicit.nil? ? ctx.tenant_id : explicit`. If non-nil, must be `Integer` (→ `to_s`)
   or non-empty valid UTF-8 `String` ≤ 255 without NUL, and MUST NOT equal `GLOBAL_SCOPE`
   (`"__global__"`). Empty String `""` and `false` raise `InvalidVersionError` (on write) or
   `ArgumentError` (on read/query/prune).
4. `request_id` (≤ 255), `transaction_id` (≤ 255), `reason` (≤ 1000): fallback uses explicit `.nil?`
   (`explicit.nil? ? ctx.field : explicit`); if `""`, normalized to `nil`; otherwise must be a valid
   UTF-8 String without NUL within length limit (so `false` raises `InvalidVersionError`).
5. `metadata`: normalize `ctx.metadata` (if non-nil) and explicit `metadata` (if non-nil; must be
   `Hash` or `nil`, else `InvalidVersionError`), stringifying & UTF-8-normalizing keys and checking
   intra-Hash collisions before merging (explicit keys override context keys). Redact keys matching
   `policy.redact` (metadata redaction NEVER adds keys to `Version#redacted_fields`). Always stored
   as a deeply frozen `Hash` (default `{}`).
6. `state` & `changes` (applying `policy`):
   - Top-level keys of `before`/`after` must be `String` or `Symbol`, normalized to UTF-8 BEFORE
     collision check, `only`/`except` filtering, and `casecmp?` redaction matching (preventing
     `ASCII-8BIT` redaction bypass).
   - **Depth & cycle guard:** Root Hash is depth `0`; each nested Hash/Array increments depth by `1`;
     depth `> 32` raises `InvalidVersionError`. Cycle detection uses an **active ancestor stack**
     (identity-compared `compare_by_identity` Hash pushed on enter and popped in `ensure`), so
     shared non-cyclic references like `{a: obj, b: obj}` succeed while true cycles raise
     `InvalidVersionError`.
   - **Consistent `nil` redaction rule (all depths):** For any Hash key (top-level or nested) whose
     UTF-8 String form matches `policy.redact` via `casecmp?`:
     - If its value is `nil`, the redacted value is `nil`.
     - If its value is non-nil, the redacted value is `REDACTED` (`"[REDACTED]"`) without
       inspecting or serializing the raw value.
   - **Recursive normalization & secret-leaf tracking:** Walking any attribute value returns
     `[normalized_value, has_redacted_leaf, secret_leaves]` where `has_redacted_leaf` propagates
     upward through BOTH `Hash` AND `Array` elements at any depth, and `secret_leaves` maps each
     redacted leaf path (Array of normalized keys / Array indices) to its raw value (never leaving
     `Normalizer` and never included in errors or serialized JSON).
   - **Building `state` (for `create`/`update`/`restore`; `nil` for `destroy`):**
     - Only keys present in filtered `after` (`after.key?(k)`) are included in `state` (preserving
       `nil`-valued keys present in `after`).
     - Any top-level key `k` that itself matches `policy.redact` OR whose `after` or `before`
       subtree has `has_redacted_leaf == true` is added to `redacted_fields` (sorted unique frozen
       `Array<String>`).
   - **Building `changes` (`{} → state` on `create`, `before → after` on `update`/`restore`,
     `before → {}` on `destroy`):**
     - For every tracked key `k` in `(before.keys | after.keys).sort`:
       - Top-level redacted key: if `before_raw != after_raw`, record
         `changes[k] = [before_raw.nil? ? nil : REDACTED, after_raw.nil? ? nil : REDACTED]`
         (omitting `nil → nil` or equal raw values).
       - Non-redacted top-level key: if `norm_before != norm_after || secret_leaves_before !=
         secret_leaves_after`, record `changes[k] = [norm_before, norm_after]` (detecting nested
         secret rotation without false positives from Symbol-vs-String keys or Time formatting, and
         omitting `nil → nil` pairs consistently).
   - **Canonical JSON & payload limits:** Serialize `state` (nil for `destroy`), `changes`,
     `redacted_fields`, and `metadata` via `CanonicalJSON.generate`. Enforce
     `bytesize <= max_payload_bytes` separately on `state_json` (if non-nil), `changes_json`, and
     `metadata_json`; overflow raises `InvalidVersionError` naming the field without truncating.
   - Deep-freeze all Strings, Arrays, and Hashes.

### ContextScope & Rack Middleware (`context_scope.rb`, `middleware.rb`)

- **`ContextScope`:** Uses a single fixed fiber storage key `Fiber[:mankai_history_contexts]`
  holding an immutable `Hash` keyed by `self` (no dynamic Symbols; child threads/fibers inherit a
  copy-on-write snapshot automatically in Ruby 3.3+).
  - `#current`: returns `(Fiber[:mankai_history_contexts] || {})[self] || Context::EMPTY`.
  - `#with(context_or_hash) { ... }`: requires `Context` or `Hash` AND a block (else
    `ArgumentError`). Replaces the active context with `context_or_hash` (a Hash builds a fresh
    `Context.new(**hash)` from `Context::EMPTY`, matching `mankai-audit`; use
    `scope.with(scope.current.with(...))` or `#update` to preserve existing fields) and restores
    the previous entry in `ensure` (deleting `self` key if none was active).
  - `#update(**attrs)`: replaces current context with `current.with(**attrs)` inside the active
    `with` block; raises `ConfigurationError` outside a `with` block.
  - `#with_transaction(reason: nil, transaction_id: nil, metadata: nil) { ... }`: requires a block
    (else `ArgumentError`). Uses explicit `.nil?` checks:
    - `tid = transaction_id.nil? ? TRANSACTION_ID.generate : transaction_id` (must be non-empty
      valid UTF-8 String ≤ 255 without NUL, else `InvalidVersionError`).
    - `resolved_reason = reason.nil? ? current.reason : reason`.
    - `merged_metadata`: if `metadata.nil?`, keeps `current.metadata`; otherwise validates `metadata`
      is a `Hash`, stringifies keys of both `current.metadata` and `metadata` (checking intra-Hash
      collisions → `InvalidVersionError`), and merges with `metadata` winning.
    - Opens a nested `with(current.with(transaction_id: tid, reason: resolved_reason, metadata: merged_metadata))`.
- **`Middleware`:** 100% Hanami-free and frozen (`freeze` at end of `initialize`), zero post-init
  ivar mutation (`PRINCIPLES.md` #3, #11, #12):
  - `Middleware.new(app, scope:, actor: nil, tenant: nil, request_id: nil)`:
    - `scope` must be a `ContextScope` or respond to `:call` (else `ConfigurationError`).
    - `actor`, `tenant`, `request_id` must be `nil` or respond to `:call` (else `ConfigurationError`).
  - `#call(env)`:
    1. Resolve `resolved = @scope.is_a?(ContextScope) ? @scope : @scope.call`; verify
       `resolved.is_a?(ContextScope)` (else `ConfigurationError`).
    2. Extract `raw_req_id = @request_id ? @request_id.call(env) : env["HTTP_X_REQUEST_ID"]`.
       Sanitize: if not a `String`, drop to `nil`; if `ASCII-8BIT`, copy as UTF-8, else encode to
       UTF-8 (`invalid: :replace, undef: :replace, replace: "?"`), `scrub("?")`,
       `delete("\u0000")`; drop to `nil` if empty or length > 255.
    3. Resolve `actor = @actor&.call(env)` and `tenant_id = @tenant&.call(env)`.
    4. Run `resolved.with({actor:, tenant_id:, request_id: req_id}) { @app.call(env) }`.
  - Requires zero Rack classes at runtime.

### Recorder (`recorder.rb`)

Constructor validation order (matching error table): `store` (responds to `append`, `versions`,
`fetch`, `latest`, `at`, `query`, `prune`), `context` (`ContextScope`), `policies`,
`default_except`, `default_redact_keys`, `skip_unchanged`, `max_payload_bytes`, `clock`,
`instrumenter`. Immutable after `initialize`. To stay within Reek's `max_instance_variables: 6`
without suppressing smells, `Recorder` stores `@store`, `@context`, `@policy_registry`,
`@normalizer`, `@clock`, and `@instrumenter` (6 ivars) and exposes reader methods delegating
`policies`, `default_except`, `default_redact_keys`, `skip_unchanged`, and `max_payload_bytes` to
`@policy_registry` / `@normalizer` (annotate public multi-kwarg methods like `query`/`prune` with
`# :reek:LongParameterList` where appropriate, matching `mankai-cache`).

All store `StandardError`s not inheriting from `Mankai::History::Error` are wrapped in `StoreError`
with `cause` preserved **inside** the `instrumenter.instrument` block so `exception:` always sees
the wrapped `StoreError`.

- **`record_create(item, state:, actor: nil, tenant_id: nil, reason: nil, metadata: nil, expected_version: nil)`** → `Success(Version)` | `Failure(:version_conflict)`:
  - Validates `expected_version` (`nil` or Integer `>= 0`, else `ArgumentError`).
  - Validates `state` (strict Hash-like check, non-nil, else `InvalidVersionError`).
  - Resolves item, actor, tenant, reason, request_id, transaction_id; normalizes with
    `policy_for(item.type)`, `created_at = truncate_time(clock.call)`, `id = VERSION_ID.generate`,
    calls `store.append(...)`.
- **`record_update(item, before:, after:, actor: nil, tenant_id: nil, reason: nil, metadata: nil, expected_version: nil)`** → `Success(Version)` | `Success(nil)` | `Failure(:version_conflict)`:
  - Validates `expected_version` (`nil` or Integer `>= 0`, else `ArgumentError`) *before*
    `skip_unchanged`.
  - Validates `before` and `after` (strict Hash-like check, non-nil, else `InvalidVersionError`).
  - Normalizes `state`, `changes`, `redacted_fields`.
  - If `changes.empty? && policy.skip_unchanged`: returns `Success(nil)` without calling the store
    (no write occurs, so `expected_version` is not checked against the store; callers requiring
    optimistic conflict checks on no-op updates configure `skip_unchanged: false`).
  - Otherwise appends `event: "update"`.
- **`record_destroy(item, before:, actor: nil, tenant_id: nil, reason: nil, metadata: nil, expected_version: nil)`** → `Success(Version)` | `Failure(:version_conflict)`:
  - Validates `expected_version` (`ArgumentError`) and `before` (strict Hash-like, non-nil,
    `InvalidVersionError`); stores `state: nil`, `changes` from `before → {}`.
- **`record_restore(item, before:, after:, from_version:, actor: nil, tenant_id: nil, reason: nil, metadata: nil, expected_version: nil)`** → `Success(Version)` | `Failure(:version_conflict)`:
  - Validates `from_version` (positive Integer, else `ArgumentError, "invalid from_version: must be
    a positive Integer"`) and `expected_version` (`ArgumentError`).
  - `before` may be `nil` (restoring a destroyed item) or strict Hash-like; `after` must be
    non-nil strict Hash-like. Always appends `event: "restore"`, `restored_from_version: from_version`.
- **`versions(item, tenant_id: nil, order: :desc, limit: 50, cursor: nil)`** → `Success(Page)` | `Failure(:invalid_cursor)`:
  - Validates `item`, `tenant_id` (`ArgumentError` on invalid read-path `tenant_id`), `order`
    (`:asc`/`:desc`), `limit` (`1..1000`) *before* decoding `cursor` (expecting `kind == :ver`).
  - Scopes fail-closed to `scope_key`. Requests `limit + 1` rows from `store.versions`; builds
    `"ver"` `next_cursor` when `rows.size > limit`.
- **`fetch(item, version:, tenant_id: nil)`** → `Success(Version)` | `Failure(:not_found)` (`version` positive Integer, else `ArgumentError`).
- **`latest(item, tenant_id: nil)`** → `Success(Version)` | `Failure(:not_found)`.
- **`at(item, time:, tenant_id: nil)`** → `Success(Version)` | `Failure(:not_found)` (`time.is_a?(Time)`, else `ArgumentError`; passes `format_time(time)` to `store.at`).
- **`diff(item, from:, to:, tenant_id: nil)`** → `Success(Diff)` | `Failure(:not_found)` (`from`/`to` positive Integers, else `ArgumentError`).
- **`restore_attributes(item, version:, tenant_id: nil)`** → `Success(RestorePlan)` | `Failure(:not_found)` | `Failure(:destroyed)`:
  - Fetches `version`; returns `Failure(:destroyed)` if `ver.destroyed?` (`ver.state.nil?`).
  - Builds `RestorePlan` with `attributes = ver.state.reject { |k, _| ver.redacted_fields.include?(k) }`
    (deeply frozen) and `skipped_redacted_fields = ver.redacted_fields`.
- **`undo_attributes(item, tenant_id: nil)`** → `Success(RestorePlan)` | `Failure(:not_found)` | `Failure(:cannot_undo)` | `Failure(:destroyed)`:
  - Fetches `latest(item)` → `Failure(:not_found)` if missing; if `latest_ver.version <= 1` →
    `Failure(:cannot_undo)`; otherwise calls `restore_attributes(item, version: latest_ver.version - 1, tenant_id:)` (returning `Failure(:not_found)` if prior version was pruned or `Failure(:destroyed)` if prior version was a destroy).
- **`transaction_versions(transaction_id, tenant_id: nil, limit: 100, cursor: nil)`** → `Success(Page)` | `Failure(:invalid_cursor)`:
  - Validates `transaction_id` (non-empty valid UTF-8 String ≤ 255 without NUL, else `ArgumentError`),
    delegates to `query(transaction_id:, tenant_id:, order: :asc, limit:, cursor:)`.
- **`query(tenant_id: nil, all_tenants: false, item_type: nil, item_id: nil, event: nil, actor_type: nil, actor_id: nil, transaction_id: nil, from: nil, to: nil, order: :desc, limit: 50, cursor: nil)`** → `Success(Page)` | `Failure(:invalid_cursor)`:
  - Validates `all_tenants` (`true`/`false`), rejects `all_tenants: true` with non-nil `tenant_id:`
    (`ArgumentError`), validates `limit` (`1..1000`), `order` (`:asc`/`:desc`), `from`/`to` (`Time`;
    `from` inclusive `>=`, `to` exclusive `<`), `event` (nil or String/Symbol in `EVENTS`),
    `item_type`/`actor_type` (non-empty String/Symbol), `item_id`/`actor_id`/`tenant_id` (non-empty
    String or Integer), `transaction_id` (non-empty String) — empty Strings or wrong types raise
    `ArgumentError`.
  - After Ruby argument checks, unless `cursor.nil?`, decodes expecting `kind == :ts` (else
    `Failure(:invalid_cursor)`).
- **`prune(before: nil, keep_last: nil, preserve_latest: true, item: nil, item_type: nil, tenant_id: nil, all_tenants: false)`** → `Success(PruneResult)`:
  - Requires at least one of `before:` (`Time`) or `keep_last:` (positive `Integer`), validates
    `preserve_latest` (`true`/`false`), `all_tenants` (`true`/`false`), rejects conflicting
    `item:` + `item_type:` or `tenant_id:` + `all_tenants: true` (`ArgumentError`).
  - Converts `before` via `format_time(before)` (or `nil`) before calling `store.prune`.

### Instrumenter (`instrumenter.rb`, `@api private`)

Immutable after `initialize` (`PRINCIPLES.md` #3, #13):
- `PREFIX = "mankai.history"`, `EVENTS = %i[record prune].freeze`.
- `Instrumenter::NULL` yields `nil` directly with zero payload allocation.
- Registers `:"mankai.history.record"` and `:"mankai.history.prune"` up front when constructed with
  a non-nil notifications bus.
- Times operations with `Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond)`.
- Rescues `StandardError` ONLY (never `Exception`), isolating `block_error` around `yield(payload)`
  so subscriber exceptions never cause a second publish.
- `mankai.history.record` payload matrix (never includes `state`, `changes`, `reason`, or `metadata`;
  populated only when `payload` is non-nil):

| Outcome | Keys published (besides `time:`) |
|---|---|
| Written (`Success(Version)`) | `event:`, `item_type:`, `item_id:`, `tenant_id:`, `skipped: false`, `conflict: false`, `id:`, `version:`, `actor_type:`, `actor_id:`, `transaction_id:` |
| Skipped no-op (`Success(nil)`) | `event: "update"`, `item_type:`, `item_id:`, `tenant_id:`, `skipped: true`, `conflict: false` |
| Version conflict (`Failure(:version_conflict)`) | `event:`, `item_type:`, `item_id:`, `tenant_id:`, `skipped: false`, `conflict: true` |
| Raised error (`StoreError` / `InvalidVersionError`) | `event:`, `item_type:`, `item_id:`, `tenant_id:`, `exception:` |

- `mankai.history.prune` payload: `scope_key` (or `nil` when `all_tenants: true`), `all_tenants`,
  `deleted_count`, `items_affected`, `time:` (and `exception:` on error).

### Store Contract & Memory Store (`store.rb`, `stores/memory.rb`)

`Mankai::History::Store` documents the 7 required methods and exact wire types:

| Method | Wire Types | Returns |
|---|---|---|
| `append(scope_key:, version:, state_json:, changes_json:, redacted_fields_json:, metadata_json:, expected_version:)` | `scope_key`: String; `version`: `Version` with `version: nil`, `created_at`: UTC microsecond `Time`; JSON args: String (`state_json` may be nil); `expected_version`: nil or Integer >= 0 | `Success(Version)` or `Failure(:version_conflict)` |
| `versions(scope_key:, item_type:, item_id:, order:, limit:, after_version:)` | `order`: `:asc`/`:desc`; `limit`: Integer; `after_version`: nil or positive Integer | `Array<Version>` |
| `fetch(scope_key:, item_type:, item_id:, version:)` | `version`: positive Integer | `Version` or `nil` |
| `latest(scope_key:, item_type:, item_id:)` | Strings | `Version` or `nil` |
| `at(scope_key:, item_type:, item_id:, time:)` | `time`: 27-char `TIME_FORMAT` String | `Version` or `nil` |
| `query(scope_key:, all_tenants:, filters:, order:, limit:, after:)` | `filters`: Hash with Symbol keys (`:item_type`, `:item_id`, `:event`, `:actor_type`, `:actor_id`, `:transaction_id`, `:from`, `:to`; absent keys omitted; `:from`/`:to` are 27-char `TIME_FORMAT` Strings); `after`: nil or `Cursor` (`kind == :ts`, `created_at` is 27-char `TIME_FORMAT` String) | `Array<Version>` |
| `prune(scope_key:, all_tenants:, before:, keep_last:, preserve_latest:, item_type:, item_id:)` | `before`: nil or 27-char `TIME_FORMAT` String; `keep_last`: nil or positive Integer; `preserve_latest`: Boolean | `PruneResult` |

`Stores::Memory` holds `@versions` (`Array<Version>`) and `@heads` (`Hash<[scope_key, item_type,
item_id], Integer>`) under one `Mutex` (never yielding under the lock).
- `append`: checks `expected_version` against `@heads.fetch(key, 0)` without mutating `@heads` on
  conflict (`Failure(:version_conflict)`). On match, increments `@heads[key]` and appends frozen
  `Version`.
- `at`: selects matching item versions with `format_time(v.created_at) <= time`, returns max by
  `[format_time(v.created_at), v.version]` (matching SQL's `ORDER BY created_at DESC, version DESC`).
- `prune`: preserves `@heads` across `prune` so version numbers stay strictly monotonic.
- Test helpers: `recorded_versions` returns `@versions.dup.freeze`; `clear` empties `@versions` and
  `@heads`. Document that `Stores::Memory` is in-process only and cannot join SQL transactions.

### ProviderSource & CLI (`provider_source.rb`, `cli.rb`)

`ProviderSource < Dry::System::Provider::Source` (`from: :mankai_history, source: :history`):
- Settings (all mutable defaults frozen): `store` (`nil`, required), `policies` (`{}.freeze`),
  `default_except` (`DEFAULT_IGNORED_KEYS`), `default_redact_keys` (`DEFAULT_REDACT_KEYS`),
  `skip_unchanged` (`true`), `max_payload_bytes` (`DEFAULT_MAX_PAYLOAD_BYTES`), `notifications_key`
  (`"notifications"`), `clock` (`-> { Time.now }`).
- `prepare`: validates `config.notifications_key` (nil, or non-empty non-dot-only String/Symbol,
  else `ConfigurationError`); if non-nil and `target.key?(key)`, builds `@instrumenter =
  Instrumenter.new(target[key])` (does NOT cache `NULL` if notifications registers later).
- `start`: validates `config.notifications_key` again (in case `start` runs without `prepare`),
  checks `config.store.nil?` explicitly (so `config.store = false` raises the type error, not
  `"store is required"`), builds `@store, @owns_store = build_store`, builds `ContextScope` and
  `Recorder`, registers `"recorder"`, `"store"`, `"context"`; on `StandardError`, closes owned store
  in `rescue` before re-raising.
- `stop`: closes owned store (if `@owns_store && @store.respond_to?(:close)`) and resets `@store`,
  `@owns_store`, `@instrumenter` in `ensure`.

App configuration example:

```ruby
# config/providers/history.rb
require "mankai/history"
require "mankai/history/sql"

Hanami.app.register_provider(:history, namespace: true, from: :mankai_history, source: :history) do
  configure do |config|
    config.store = Hanami.env?(:test) ? :memory : Mankai::History::SQL.store
    config.policies = {
      "Document" => {except: %w[updated_at search_vector]},
      "User" => {redact: Mankai::History::DEFAULT_REDACT_KEYS + %w[recovery_codes]}
    }
  end
end
```

```ruby
# config/app.rb (Hanami-free lazy scope callable, composable with mankai-tenancy)
config.middleware.use Mankai::History::Middleware,
  scope: -> { Hanami.app["history.context"] },
  tenant: ->(env) { env["mankai.tenant"]&.id }
```

`CLI` (`cli.rb`, loaded only when `defined?(::Hanami::CLI::Commands::App::Command)`):
- `Mankai::History::CLI.installers` returns a thread-safe `InstallerRegistry` held in
  `private_constant :INSTALLERS` (guarded by `Mutex`, supporting `register`, `[]`, `[]=`, `fetch`,
  `delete`, `keys`).
- `Output` module provides `output` (`out`/`stdout`/`$stdout`) and `error_output`
  (`err`/`stderr`/`$stderr`).
- Rescues `Mankai::History::Error`, `ArgumentError`, `Dry::Core::Container::KeyError` (when
  defined), and `::Sequel::DatabaseError` (when defined), prints message to `error_output`, and
  exits 1.
- Commands registered under `Hanami::CLI.register "history"`:
  - `history install [--backend=sql] [--table-prefix=PREFIX] [--gateway=NAME]`:
    - When unknown backend: prints `Backend <name> has no installer (installers: <names or none>)`
      to `error_output` and exits 1.
    - When installed: prints `Created <path>` and strictly additive next-step instructions
      (`hanami db migrate` + `config/providers/history.rb` snippet).
  - `history prune [--provider=history] [--before=ISO8601] [--keep-last=N] [--item-type=TYPE] [--tenant=ID] [--all-tenants] [--no-preserve-latest]`:
    - Runs `require "hanami/prepare"`, `Hanami.app.start(provider.to_sym)`, resolves
      `Hanami.app["#{provider}.recorder"]`.
    - Parses `--before` with `Time.iso8601` (accepting standard ISO 8601 strings without requiring 6
      fractional digits; errors print `--before must be an ISO 8601 time, such as
      2026-01-01T00:00:00Z` and exit 1) and `--keep-last` with strict `Integer(val, 10)` (errors
      print `--keep-last must be a positive Integer` and exit 1).
    - Prints `deleted=<n> items=<n>` to `output` and exits 0.

### Testing Helpers (`testing.rb`, `testing/store_examples.rb`, `testing/store_contract.rb`)

- Both `Mankai::History::Testing` (RSpec) and `Mankai::History::Testing::Assertions` (Minitest)
  define `history_store`, checking `defined?(::Hanami.app?) && ::Hanami.app?` (`PRINCIPLES.md` #12)
  before reading `::Hanami.app["history.store"]`, else raising `ConfigurationError, "history test
  helpers need a store; override history_store or boot Hanami"`.
- Checks `history_store.respond_to?(:recorded_versions)`, captures
  `before = store.recorded_versions.size`, yields once (even when negated), and checks newly
  recorded versions.
- RSpec matcher: `record_history_version(item_type = nil).with(**attrs)` (Symbol `item_type`
  stringified; each `attr` matched with `expected === version.to_h.fetch(key)` so RSpec composable
  matchers, Regexp, Ranges, and exact values work cleanly; unknown `Version` keys raise
  `ArgumentError`; Ruby 3.3/3.4-safe failure messages formatting `{k: v.inspect}` manually).
- Minitest assertions: `assert_history_version_recorded(item_type = nil, **attrs) { ... }` and
  `refute_history_version_recorded(item_type = nil, **attrs) { ... }` (same `===` matching rules,
  return block value, raise `ArgumentError` without block).
- Dual framework-native store contracts (`PRINCIPLES.md` #16):
  - `mankai/history/testing/store_examples` (`RSpec.shared_examples "a mankai-history store"`)
  - `mankai/history/testing/store_contract` (`module Mankai::History::Testing::StoreContract`,
    zero RSpec dependency, host defines `#store`).

## `mankai-history-sql` Component Specifications

### `Mankai::History::SQL` (`sql.rb`)

- `SQL.store(gateway: "db.gateway", table_prefix: "history_", logger_key: "logger")` →
  `->(container) { Store.new(db: database(gateway, container), table_prefix:, logger: resolve_logger(logger_key, container)) }`.
- `SQL.database(gateway, container)`: accepts a container key `String` (catching `KeyError` →
  `ConfigurationError`), a ROM gateway responding to `:connection` (returning its `connection`), or
  a `Sequel::Database`; anything else raises `ConfigurationError`.
- `SQL.warn_about_sqlite_locking(db, logger: nil)`: tracks warned DBs via
  `private_constant :WARNED_DATABASES` (`ObjectSpace::WeakMap.new`) + `private_constant :WARN_MUTEX`
  (`Mutex.new`). Releases `WARN_MUTEX` *before* performing I/O (`PRINCIPLES.md` #3), then calls
  `logger.warn(msg)` if `logger.respond_to?(:warn)`, else `$stderr.write("#{msg}\n")` (never
  `Kernel#warn`), with `[mankai-history] SQLite connections hold Ruby's global lock while waiting
  for a database lock, stalling other threads. Add after_connect: ->(conn) { conn.busy_handler_timeout = 5000 }...`.

### SQL Store (`store.rb`)

- `Store.new(db:, table_prefix: "history_", logger: nil)` validates `:postgres`/`:mysql`/`:sqlite`
  and `table_prefix` (`is_a?(String) && encoding.ascii_compatible? && valid_encoding? &&
  match?(/\A[a-z][a-z0-9_]{0,29}\z/)`). MUST NOT define `#close` (borrows app DB).
- **Transaction options (`transaction_options_for(db)`):**
  - SQLite: `{mode: :immediate}` (acquires `RESERVED` write lock immediately, preventing
    SHARED→RESERVED upgrade `SQLite3::BusyException` that bypasses `busy_handler_timeout`).
  - MySQL / MariaDB: `{isolation: :committed}` (avoids InnoDB `REPEATABLE READ` gap-lock deadlocks
    during concurrent version-1 upserts and `prune` + `append`).
  - PostgreSQL: `{}`.
  - Note: Sequel safely skips `mode: :immediate` and `isolation:` when joining an existing caller
    transaction.
- **Trilogy UTF-8 normalization:** Private `normalize_utf8(value)` converts any non-UTF-8 String
  read from Sequel (`Encoding::BINARY` from `trilogy` on `utf8mb4_0900_bin` / `utf8mb4_nopad_bin`)
  via `String.new(value, encoding: Encoding::UTF_8)` before constructing `Version`, parsing JSON,
  or re-binding `item_heads` cursor values in `prune`.
- **`append(...)`** inside `db.transaction(**transaction_options)` (with bounded retry up to 3
  attempts on `Sequel::SerializationFailure` ONLY when `!db.in_transaction?`; immediately re-raised
  when inside a caller's transaction):
  1. **Acquire & lock head without creating phantom rows on conflict:**
     - If `!expected_version.nil? && expected_version > 0`: skip upsert entirely; run
       `ds = db[heads].where(scope_key:, item_type:, item_id:)`; `ds = ds.for_update` unless SQLite;
       `head = ds.first`. If `head.nil? || head[:current_version] != expected_version`, immediately
       return `Failure(:version_conflict)` (zero rows written to `item_heads`!).
     - Otherwise (`expected_version.nil? || expected_version == 0`):
       - Upsert `{scope_key:, item_type:, item_id:, current_version: 0, updated_at: created_at}`:
         - PostgreSQL / SQLite: `db[heads].insert_conflict(target: [:scope_key, :item_type, :item_id]).insert(row)`
         - MySQL / MariaDB: `db[heads].on_duplicate_key_update(current_version: Sequel[:current_version]).insert(row)`
       - Lock head: `ds = db[heads].where(scope_key:, item_type:, item_id:)`; `ds = ds.for_update`
         unless SQLite; `head = ds.first`.
       - If `expected_version == 0 && head[:current_version] != 0`: return
         `Failure(:version_conflict)` (row already existed, so upsert was a no-op!).
  2. `next_ver = head[:current_version] + 1`.
  3. Insert version row into `<prefix>versions` with `version: next_ver`.
  4. Update `db[heads].where(scope_key:, item_type:, item_id:).update(current_version: next_ver, updated_at: created_at)`.
  5. Return `Success(version.with(version: next_ver))` with all members deeply frozen.
- **`versions`**: `where(scope_key:, item_type:, item_id:)`, keyset `version < after_version`
  (`:desc`) or `version > after_version` (`:asc`), ordered by `version` in `order`, `limit`.
- **`fetch`**: `where(scope_key:, item_type:, item_id:, version:).first`.
- **`latest`**: `where(scope_key:, item_type:, item_id:).reverse(:version).first`.
- **`at`**: `where(scope_key:, item_type:, item_id:).where { created_at <= time }.reverse(:created_at, :version).first`
  (O(1) index seek on `versions_item_time_idx`, matching `Stores::Memory#at` even when timestamps
  are non-monotonic with `version`).
- **`query`**: applies `scope_key` (unless `all_tenants`), exact equality filters, `from`
  (`created_at >= from`), `to` (`created_at < to`), keyset `after` on `(created_at, id)`, ordered by
  `created_at, id` in `order`, `limit`.
- **`prune`**: raises `ConfigurationError, "prune must not run inside a transaction"` if
  `db.in_transaction?`. Streams matching heads from `<prefix>item_heads` in keyset batches of 500
  ordered by `(:scope_key, :item_type, :item_id)` using
  `where(Sequel.expr([:scope_key, :item_type, :item_id]) > [last_scope, last_type, last_id])`
  (normalizing each batch's `scope_key`/`item_type`/`item_id` with `normalize_utf8` before
  re-binding). For each head, inside `db.transaction(**transaction_options)`:
  - Finds `max_ver = db[versions].where(scope_key:, item_type:, item_id:).max(:version)` (skip if nil).
  - If `keep_last`: finds `keep_floor = db[versions].where(scope_key:, item_type:, item_id:).reverse(:version).offset(keep_last - 1).limit(1).get(:version)` (if nil, fewer than `keep_last` rows exist → skip item).
  - Builds delete dataset `ds = db[versions].where(scope_key:, item_type:, item_id:)`:
    - `ds = ds.where { version < max_ver }` if `preserve_latest`
    - `ds = ds.where { created_at < before }` if `before`
    - `ds = ds.where { version < keep_floor }` if `keep_last`
  - Executes `deleted = ds.delete`; if `deleted > 0`, adds to `deleted_count` and increments
    `items_affected`. Never decrements or deletes `<prefix>item_heads`!

### SQL Tables (`templates/create_mankai_history_tables.rb.erb`)

Generated migrations pass Hanakai's `.rubocop.yml` (`# frozen_string_literal: true`, no redundant
ternary parens). All composite indexes stay strictly under InnoDB's 3,072-byte `utf8mb4` limit
(max 2,676 bytes):

```ruby
# frozen_string_literal: true

<%= migration_dsl %>.migration do
  up do
    mysql_collation = database_type == :mysql && mariadb? ? "utf8mb4_nopad_bin" : "utf8mb4_0900_bin"
    exact = {postgres: {collate: :C}, mysql: {collate: mysql_collation}}.fetch(database_type, {})
    table = database_type == :mysql ? {charset: "utf8mb4", collate: mysql_collation} : {}
    text = database_type == :mysql ? "mediumtext" : "text"

    create_table? :<%= p %>item_heads, **table do
      String :scope_key, size: 255, null: false, **exact
      String :item_type, size: 100, null: false, **exact
      String :item_id, size: 255, null: false, **exact
      Bignum :current_version, null: false
      String :updated_at, size: 27, fixed: true, null: false, **exact

      primary_key [:scope_key, :item_type, :item_id]
      index [:scope_key, :item_type], name: :<%= p %>item_heads_type_idx
    end

    create_table? :<%= p %>versions, **table do
      String :id, size: 30, primary_key: true, **exact
      String :scope_key, size: 255, null: false, **exact
      String :item_type, size: 100, null: false, **exact
      String :item_id, size: 255, null: false, **exact
      Bignum :version, null: false
      String :event, size: 16, null: false, **exact
      String :tenant_id, size: 255, **exact
      column :state, text, **exact
      column :changes, text, null: false, **exact
      column :redacted_fields, text, null: false, **exact
      String :actor_type, size: 100, **exact
      String :actor_id, size: 255, **exact
      String :reason, size: 1000, **exact
      String :request_id, size: 255, **exact
      String :transaction_id, size: 255, **exact
      column :metadata, text, null: false, **exact
      Bignum :restored_from_version
      String :created_at, size: 27, fixed: true, null: false, **exact

      index [:scope_key, :item_type, :item_id, :version], unique: true, name: :<%= p %>versions_item_ver_idx
      index [:scope_key, :item_type, :item_id, :created_at, :version, :id], name: :<%= p %>versions_item_time_idx
      index [:scope_key, :created_at, :id], name: :<%= p %>versions_scope_time_idx
      index [:scope_key, :transaction_id, :created_at, :id], name: :<%= p %>versions_tx_idx
      index [:scope_key, :actor_type, :actor_id, :created_at, :id], name: :<%= p %>versions_actor_idx
    end
  end

  down do
    drop_table? :<%= p %>versions
    drop_table? :<%= p %>item_heads
  end
end
```

### Migration & Diagnostics (`migration.rb`, `diagnostics.rb`, `hanami_diagnostics.rb`)

- `Migration`: `NAME = "create_mankai_history_tables"`, `ALLOWED_DSLS = %w[ROM::SQL Sequel].freeze`.
  - Validates `table_prefix` (encoding guard + `/\A[a-z][a-z0-9_]{0,29}\z/`), `migration_dsl`
    (`ALLOWED_DSLS`), and non-nil `gateway` (`/\A[a-z_][a-z0-9_]*\z/`, mapping `"default"` to
    `"migrate"`).
  - `apply(db, direction = :up, table_prefix: "history_")` executes pure-Ruby Sequel DDL (zero
    `eval`, satisfying `Mankai/NoUnsafeEval`). Both `:up` and `:down` are idempotent (`create_table?`
    / `drop_table?`).
- `Diagnostics::MissingTables`:
  - Matches missing table names anchored on Mankai's history naming convention
    `/\w*history_(?:versions|item_heads)\b|\w*item_heads\b/` across SQLite (`no such table:`),
    PostgreSQL (`relation "..." does not exist`), and MySQL/MariaDB (`Table '...' doesn't exist`),
    avoiding false positives on unrelated app tables like `schema_versions`.
  - Walks the `exception.cause` chain with a `compare_by_identity` cycle guard so it matches both
    raw `Sequel::DatabaseError` and wrapped `Mankai::History::StoreError`.
  - `hanami_diagnostics.rb` (Zeitwerk-ignored) registers **both** `"Sequel::DatabaseError"` and
    `"Mankai::History::StoreError"` with `"Mankai::History::SQL::Diagnostics::MissingTables"`.
  - Remediation hint suggests `bundle exec hanami history install` and `bundle exec hanami db migrate`.
- **Optional PostgreSQL RLS compatibility:** Multi-tenant apps using `mankai-tenancy-sql` can enable
  PostgreSQL RLS on `history_versions` and `history_item_heads` with `tenant_column: :scope_key` in
  their own migration (documented in `mankai-history-sql` README).

## Testing Strategy

- Separate suites per gem (`make test/history`, `make test/history-sql`), SQLite temp DB by default,
  `DATABASE_URL` for PostgreSQL/MySQL/MariaDB in CI/owner matrix (never starting Docker/Podman
  locally).
- Both gems include `spec/integration/loading_spec.rb` verifying `gem_loader.eager_load(force: true)`
  and error inheritance.
- Core gem runs both `it_behaves_like "a mankai-history store"` (RSpec) and a plain host class
  exercising `Mankai::History::Testing::StoreContract` (Minitest, zero RSpec coupling).
- SQL gem runs `it_behaves_like "a mankai-history store"` plus SQL-specific tests: transaction
  commit/rollback, concurrent multi-thread appends on the same item (`>= 3` threads, including
  version-1 race), optimistic `expected_version` conflict asserting `db[heads].count` stays `0`
  (zero phantom `current_version: 0` rows standalone and inside committed outer transactions),
  non-ASCII UTF-8 round-trip (`"café 日本語 🚀"` catching Trilogy `Encoding::BINARY`),
  `ENV["TZ"] = "America/New_York"` round-trip, MySQL/MariaDB case & trailing-space exact matching,
  non-monotonic timestamp `at(item, time:)` test matching `Stores::Memory#at`, `prune` inside
  transaction rejection, `prune` preserving monotonic version numbers across subsequent writes,
  `Migration.apply(:up)` idempotency & `:down` reversibility, `Diagnostics::MissingTables` (for both
  raw `Sequel::DatabaseError` and wrapped `Mankai::History::StoreError`), SQLite busy-handler
  warning (once per DB via `logger.warn` / `$stderr.write`), and CLI installer hook.
- CLI specs follow `gems/mankai-workflows/spec/unit/mankai/workflows/cli_spec.rb` (no `remove_const`
  required, so `tools/quality/rubocop/rules.yml` stays untouched): stub `Hanami::CLI` before
  `Hanami::CLI::Commands::App::Command` (with `#out` and `#err`), prepend `spec/support/load_path`
  with `$LOAD_PATH.unshift`, and verify clean teardown after each example.

## Risks / Trade-offs

- [Full snapshot per version uses more storage than deltas] → Configurable `only:`/`except:`
  policies exclude volatile or large columns, `max_payload_bytes` bounds individual rows, and
  `prune(before:, keep_last:)` reclaims storage losslessly.
- [Per-item head lock serializes concurrent updates to the same record] → Lock scope is a single
  `(scope_key, item_type, item_id)` row, so different records and tenants never block each other;
  docs advise keeping transactions short.
- [Redacted nested attributes exclude the entire top-level attribute from `RestorePlan`] → Prevents
  `"[REDACTED]"` from ever overwriting live nested secrets; callers needing partial nested restore
  can inspect `Version#state` and merge non-redacted subkeys explicitly.
- [`item_heads` rows remain after `prune`] → Intentional so version numbers never reset or collide;
  each row is tiny (~100 bytes).

## Migration Plan

New gems; no existing app migrates from a prior version. Release `mankai-history` 0.1.0 before
`mankai-history-sql` 0.1.0 (core before SQL). Rollback for an app: remove provider/Gemfile entries
and run the reversible migration `down` to drop `history_versions` and `history_item_heads`.
