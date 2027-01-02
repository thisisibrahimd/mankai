# Spec Delta

## Purpose

Propagates actor, tenant, request id, logical transaction id, reason, and shared metadata per request or unit of work without globals, using fiber-local scoping and Hanami-free Rack middleware.

## ADDED Requirements

### Requirement: Context value
`Mankai::History::Context` SHALL be a `Data` value with optional members `actor`, `tenant_id`, `request_id`, `transaction_id`, `reason`, and `metadata` (all defaulting to nil). `metadata` SHALL be nil or a `Hash` (else `InvalidVersionError`), deeply copied and frozen without mutating caller-owned objects. `Context::EMPTY` SHALL have all members nil.

#### Scenario: Deep copy protects shared context metadata
- **WHEN** `meta = {tags: ["a"]}`, `ctx = Context.new(metadata: meta)`, and `meta[:tags] << "b"` runs
- **THEN** `ctx.metadata[:tags]` is still `["a"]` and frozen

### Requirement: ContextScope fiber-local state
`Mankai::History::ContextScope` SHALL store per-scope state inside a single fixed `Fiber[:mankai_history_contexts]` immutable Hash keyed by `self` (no dynamic Symbols). `#with(context_or_hash) { ... }` SHALL require a `Context` or `Hash` and a block (else `ArgumentError`), replace the active context for the block (a Hash builds from `Context::EMPTY`), and restore the prior context in `ensure`. `#current` SHALL return `Context::EMPTY` when inactive.

#### Scenario: Restored after exception
- **WHEN** a block passed to `scope.with(tenant_id: "acme")` raises an error
- **THEN** `scope.current` is restored to its previous value before the error propagates

#### Scenario: Separate scopes isolated
- **WHEN** scope A has an active context with tenant `"a"` and scope B has none
- **THEN** `scope_b.current` equals `Context::EMPTY`

### Requirement: Updating context and logical transactions
`ContextScope#update(**attrs)` SHALL replace the active context inside the innermost `with` block and raise `ConfigurationError` outside any `with` block. `ContextScope#with_transaction(reason: nil, transaction_id: nil, metadata: nil) { ... }` SHALL require a block, use explicit `.nil?` fallbacks, assign `TRANSACTION_ID.generate` when `transaction_id.nil?`, and merge `metadata` after stringifying keys (checking intra-Hash collisions).

#### Scenario: Grouping multi-record edits with metadata merge
- **WHEN** code inside a context with `metadata: {source: "web"}` calls `scope.with_transaction(reason: "Bulk reprice", metadata: {"source" => "bulk"})`
- **THEN** recorded versions share the same `htx_`-prefixed `transaction_id`, `reason: "Bulk reprice"`, and `metadata["source"] == "bulk"` without key collisions

### Requirement: Hanami-free immutable Rack middleware
`Mankai::History::Middleware.new(app, scope:, actor: nil, tenant: nil, request_id: nil)` SHALL be immutable (`freeze`d) after `initialize`, SHALL NOT reference `Hanami`, and SHALL accept a `ContextScope` or zero-arg callable returning one (evaluated per request; invalid values raise `ConfigurationError`). Request ids SHALL be sanitized to valid UTF-8 without NUL (non-String, empty, or > 255 chars become nil).

#### Scenario: Lazy scope callable in Hanami app
- **WHEN** middleware is configured with `scope: -> { Hanami.app["history.context"] }` and `tenant: ->(env) { env["mankai.tenant"]&.id }`
- **THEN** each request resolves the current scope and stamps `tenant_id` and sanitized `request_id` on recorded versions

#### Scenario: Invalid scope raises ConfigurationError
- **WHEN** `Mankai::History::Middleware.new(app, scope: nil)` is called
- **THEN** `Mankai::History::ConfigurationError` is raised
