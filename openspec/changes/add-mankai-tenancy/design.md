# Design

## Context

See `proposal.md` for motivation and scope. Key constraints from `PRINCIPLES.md` and the existing
Mankai monorepo shape every technical decision below:

- **Zero coupling to existing gems:** `mankai-jobs`, `mankai-workflows`, `mankai-cache`, and
  `mankai-sockets` already expose public extension points (`enqueue_middleware`/`middleware`,
  `client_interceptors`/`workflow_interceptors`/`activity_interceptors`, `Mankai::Cache::Store`,
  and `authenticator`/`Stream.of`/`Broadcaster`). `mankai-tenancy` plugs into those hooks with zero
  runtime gem dependency on sibling gems and zero modifications to them.
- **No globals, no monkey patching, JRuby thread safety (Principles #1, #2, #3, #14):** Hanami 3
  memoizes container components across threads and supports JRuby without a GVL. No class-level
  mutable state, no `Mankai::Tenancy.current` global, and no reopening of `Sequel::Database`,
  `Hanami::Action`, or Ruby core classes.
- **Cheap, lazy boot & fork safety (Principle #9):** `ProviderSource#prepare` registers
  `notifications` events up front; `ProviderSource#start` executes zero DB queries, spawns zero
  threads, and allocates zero extra `Sequel.connect` pools; `ProviderSource#stop` detaches only
  owned resources and never disconnects the app's `Sequel::Database`.
- **Database matrix (Principle #16 & #17):** `mankai-tenancy-sql` must pass the 4-database matrix
  (SQLite, PostgreSQL 16–19, MySQL 9/26, MariaDB 12–13) with 100% Sequel DSL (zero `Sequel.lit`),
  UTC timestamps, and real PostgreSQL non-superuser RLS integration tests.
- **Verified cross-gem mechanics in this repo:**
  - `mankai-jobs-sql` (`Store#finish_within_transaction`) opens `db.transaction` *before* calling
    `Runner#perform` and its perform `middleware`.
  - `mankai-workflows` executes workflow replay inside `CallGuard` (forbidding DB/IO calls),
    propagates `WorkflowStarted` metadata automatically to `start_child` runs, invokes
    `client_interceptors` on `:start`, `:retry` (`workflow_type: nil`), and `:signal_with_start`,
    invokes `activity_interceptors` outside `FiberScheduler` for both regular and `local_activity`
    calls (inside the open workflow task transaction for `local_activity`), and does *not* invoke
    `workflow_interceptors` during `Client#query` or `validate_update`.
  - `mankai-cache-sql` stores keys in a `File :key` binary column indexed by an 8-byte SHA-256
    `key_hash`, so length-prefixed tenant keys never hit VARCHAR limits.
  - `mankai-sockets` executes `hello` / `authenticator` on a pooled executor thread rather than the
    Rack upgrade thread; only `Rack::Request#env` crosses that thread boundary. `Authentication`
    converts a `nil` authenticator return to an anonymous identity when `allow_anonymous: true`,
    whereas an exception rescued by `invoke_authenticator` always returns `CloseCode::UNAUTHORIZED`.
  - `sequel-5.111.1` `Database#transaction` recursively calls `self.transaction` when `opts[:retry_on]`
    is set, yields without opening a transaction for `skip_transaction: true` or `savepoint: :only`
    outside a transaction, and calls `add_transaction` before `begin_transaction`.
  - `rack-3.2.9` `Rack::Request#host` prefers `HTTP_X_FORWARDED_HOST` over `HTTP_HOST` by default,
    and `Rack::Builder#use(middleware, *args)` invokes `middleware.new(app, *args)`.

## Goals / Non-Goals

**Goals:**
- Fail-closed multi-tenancy from HTTP edge through SQL/RLS, jobs, workflows, cache, and sockets.
- First-class PostgreSQL RLS safe under Sequel connection pooling, Puma threads, and PgBouncer
  transaction pooling (`SET LOCAL` via `set_config(..., true)`).
- Application-level SQL/ROM scoping that works identically across SQLite, PostgreSQL, MySQL, and
  MariaDB (and adds defense-in-depth on PostgreSQL).
- Decoupled `SQL.store` and `SQL.enforcer` so apps with existing `organizations`/`workspaces`
  tables can use RLS and scoping without adopting `tenancy_tenants` tables.

**Non-Goals:**
- Schema-per-tenant (`SET search_path`) or database-per-tenant connection sharding (this change
  targets shared-schema row-level multi-tenancy).
- Authorization / RBAC / workspace memberships (belongs in a future `mankai-authz` gem).
- Automatic table discovery or implicit mutation of app repositories/models without opt-in.

## Decisions

### 1. Package Layout, Dependencies & Zeitwerk Ignores

```
gems/mankai-tenancy/
  mankai-tenancy.gemspec          # runtime deps: dry-monads, dry-schema, dry-system, mankai-id, rack, zeitwerk
  lib/mankai-tenancy.rb           # hyphenated entry shim (ignored by Zeitwerk, requires "mankai/tenancy")
  lib/mankai/tenancy.rb           # Zeitwerk setup, ProviderSource registration, CLI hook
  lib/mankai/tenancy/
    version.rb                    # ignored by Zeitwerk
    errors.rb                     # ignored by Zeitwerk; Error < StandardError + subclasses
    ids.rb                        # tnt_ prefixed lowercase ULID generator via mankai-id
    tenant.rb                     # Data.define(:id, :slug, :status, :metadata)
    context.rb                    # Data.define(:mode, :tenant, :source, :reason, :enforced) + NONE / .none
    page.rb                       # Data.define(:items, :next_cursor)
    runtime.rb                    # Container component ("tenancy"); Fiber-local context manager
    store.rb                      # Store contract module + input validation helpers
    stores/memory.rb              # Thread-safe Mutex-guarded in-memory store
    resolvers/
      host_extractor.rb           # Safe HTTP_HOST / optional X-Forwarded-Host parser + DNS validation
      subdomain.rb                # Base-domain allowlist + reserved subdomains
      custom_domain.rb            # Verified custom domain lookup + ignore_domains
      header.rb                   # Strict HTTP header lookup
      path.rb                     # Explicit path prefix + segment-boundary & traversal guards
      session.rb                  # Safe rack.session lookup with key-presence & type checks
      composite.rb                # Ordered multi-resolver with :strict (default) or :first_match
    middleware.rb                 # Rack 3 Middleware + Middleware::Factory (#new(app) / #call(app))
    integrations/
      jobs.rb                     # mankai-jobs dual enqueue + perform middleware
      workflows.rb                # mankai-workflows client, workflow, and activity interceptors
      scoped_cache_store.rb       # Mankai::Cache::Store tenant-prefixed wrapper
      sockets.rb                  # wrap_authenticator, TenantIdentity, scoped_stream, ScopedBroadcaster, with_subscription_tenant
    instrumenter.rb               # Pre-registered mankai.tenancy.* events + Instrumenter::NULL
    logging.rb                    # Structured tagged logger helper
    provider_source.rb            # Dry::System.register_provider_source(:tenancy, group: :mankai_tenancy, source: ProviderSource)
    cli.rb                        # ignored by Zeitwerk; `hanami tenancy install|verify`
    testing.rb                    # ignored by Zeitwerk
    testing/                      # ignored by Zeitwerk
      fake_clock.rb
      helpers.rb
      store_examples.rb           # RSpec shared examples "a mankai-tenancy store"
      minitest_store_contract.rb  # Minitest module
  spec/integration/loading_spec.rb

gems/mankai-tenancy-sql/
  mankai-tenancy-sql.gemspec      # runtime deps: dry-monads, mankai-tenancy (~> 0.1.0), sequel (~> 5.0), zeitwerk
                                  # metadata["hanami_diagnostics"] = "lib/mankai/tenancy/sql/hanami_diagnostics.rb"
  lib/mankai-tenancy-sql.rb       # hyphenated entry shim (ignored by Zeitwerk, requires "mankai/tenancy/sql")
  lib/mankai/tenancy/sql.rb       # Zeitwerk setup, .store / .enforcer / .scope / .verifier factories, CLI.installers[:sql]
  lib/mankai/tenancy/sql/
    version.rb                    # ignored by Zeitwerk
    errors.rb                     # ignored by Zeitwerk; UnsupportedDatabaseError, TransactionRequiredError (< Mankai::Tenancy::Error)
    identifiers.rb                # Strict SQL/GUC identifier validation
    store.rb                      # 4-DB SQL Store (tenancy_tenants, tenancy_domains)
    enforcer.rb                   # PostgreSQL set_config(..., true) transaction enforcer
    sequel_extension.rb           # Per-instance Sequel::Database extension (via db.extend)
    rls.rb                        # Idempotent RLS.enable / RLS.disable migration helpers
    dataset_scoping.rb            # 4-DB Sequel dataset scoping + chained write guards (ScopedDataset)
    scoped_relation.rb            # Opt-in ROM::Relation / Hanami::DB::Relation mixin
    verifier.rb                   # pg_roles / pg_class / pg_policies Verifier + VerificationReport / VerificationIssue
    migration.rb                  # Migration.render / install / apply (zero eval)
    diagnostics.rb                # MissingTables, RlsPolicyViolation, TenantMissing
    hanami_diagnostics.rb         # ignored by Zeitwerk; registers Diagnostics with Hanami::Diagnostics
    templates/                    # ignored by Zeitwerk
      create_tenancy_tables.rb.erb
  spec/integration/loading_spec.rb
```

Zeitwerk inflects `"sql" => "SQL"`, `"rls" => "RLS"`, `"ids" => "IDs"`, `"cli" => "CLI"`.
`tools/principles/rubocop/rules.yml` adds `"gems/*/lib/mankai/tenancy.rb"` to `Mankai/NoHanamiInCore`
exclusions (matching `cache.rb`, `jobs.rb`, `sockets.rb`, `workflows.rb`).

### 2. Error Hierarchy, Value Objects & Result Contract (Principles #4 & #5)

All custom errors inherit from `Mankai::Tenancy::Error < StandardError` with actionable messages:
- `ConfigurationError` — invalid provider, resolver, store, enforcer, or identifier config.
- `TenantMissingError` — tenant required (`current!`, `current_id!`, unscoped cache/SQL/socket/job/workflow access).
- `TenantNotFoundError` — tenant ID referenced by job/workflow/socket/explicit `with_tenant(id)` no longer exists in store.
- `InactiveTenantError` — tenant has `status` `:suspended` or `:deleted` when active status is required.
- `TenantSwitchError` — nested `with_tenant(b)` inside `with_tenant(a)` without `allow_switch: true`, or smuggled `ScopedDataset` executed under a different tenant.
- `TenantMismatchError` — SQL `insert`/`update`, `ScopedBroadcaster`, or `ScopedRelation` passed a `tenant_id` differing from active tenant.
- `BypassDisabledError` — `without_tenant` or `tenant_bypass` job invoked when `allow_bypass: false`.
- `UnsupportedOperationError` — e.g. `ScopedCacheStore#clear` while inside tenant scope, or raw non-Hash SQL update on `ScopedDataset`.
- `Mankai::Tenancy::SQL::UnsupportedDatabaseError < Mankai::Tenancy::Error` — PostgreSQL RLS requested on SQLite/MySQL/MariaDB without explicit opt-in.
- `Mankai::Tenancy::SQL::TransactionRequiredError < Mankai::Tenancy::Error` — tenant-scoped query executed outside a transaction when `outside_transaction: :raise`.

Core value objects:
- `Tenant = Data.define(:id, :slug, :status, :metadata)` — defaults: `slug: nil, status: :active, metadata: {}`. `id` matches `/\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z/` (1–128 ASCII bytes; no `:`). `slug` (when non-nil) normalized lowercase matching `/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/` (1–63 chars). `status` in `%i[active suspended deleted]`. `metadata` deep-frozen JSON-safe Hash without mutating caller's Hash. Helper `#active?` (`status == :active`).
- `Context = Data.define(:mode, :tenant, :source, :reason, :enforced)` — defaults: `tenant: nil, source: :none, reason: nil, enforced: true`. `Context::NONE` (and `Context.none` alias) has `mode: :none, tenant: nil, source: :none, reason: nil, enforced: true`. `Context#enforced_context` returns `self` when `enforced` is `true`, and `Context::NONE` when `enforced` is `false`.
- `Page = Data.define(:items, :next_cursor)` — `items` frozen Array of `Tenant`; `next_cursor` String or `nil`.

Store write contracts (`Dry::Monads::Result`):
- `create(tenant)` -> `Success(Tenant)` | `Failure(:already_exists | :slug_taken | :invalid)`
- `update(id, slug: UNSET, status: UNSET, metadata: UNSET)` -> replaces only supplied fields (`UNSET` preserves existing), returns `Success(Tenant)` | `Failure(:not_found | :slug_taken | :invalid)`
- `list(status: nil, limit: 100, cursor: nil)` -> orders by `id ASC`, validates `1 <= limit <= 1000`, fetches `limit + 1` rows so exact-boundary last page sets `next_cursor: nil`; cursor is the last returned `id`.
- `add_domain(tenant_id, domain, verified: false)` -> normalizes lowercase without trailing dot, validates DNS hostname; returns `Success(normalized_domain)` | `Failure(:not_found | :already_exists | :domain_taken | :invalid)` (`:already_exists` if already owned by `tenant_id`, `:domain_taken` if owned by another tenant).
- `verify_domain(tenant_id, domain)` -> `Success(normalized_domain)` | `Failure(:not_found)`
- `remove_domain(tenant_id, domain)` -> `Success(normalized_domain)` | `Failure(:not_found)`

### 3. Fiber-Local Immutable-Map Context Storage, `enforced_context`, and `Runtime` ↔ `Enforcer` Binding

Each `Runtime` stores its active `Context` in `Fiber[:mankai_tenancy_contexts]` as an immutable
frozen Hash `{@token => context}` (`@token = Object.new.freeze`). On `with_tenant` /
`without_tenant`:

```ruby
previous_map = Fiber[STORAGE_KEY] || EMPTY_MAP
previous_ctx = previous_map.fetch(@token, Context::NONE)
Fiber[STORAGE_KEY] = previous_map.merge(@token => new_ctx).freeze
```

and in `ensure`: restores `previous_map` (setting `Fiber[STORAGE_KEY] = nil` when empty).

- **Bidirectional `Runtime` ↔ `Enforcer` wiring (no constructor cycle):**
  - `Runtime.new(store: nil, enforcer: nil, ids: nil, allow_bypass: true, instrumenter: nil, logger: nil)`
    exposes Mutex-guarded `attach_enforcer(enforcer)` and `detach_enforcer(enforcer)` (detaching
    only when `@enforcer.equal?(enforcer)`). `Runtime#transaction(**opts, &block)` delegates to the
    attached enforcer (`enforcer.transaction(**opts, &block)`), or yields directly when no enforcer
    is attached.
  - `SQL::Enforcer.new(db:, runtime:, setting: "app.tenant_id", bypass_setting: nil, outside_transaction: :wrap, rls: :require, install_extension: true, instrumenter: nil)`
    validates `db`/`rls` immediately (raising `UnsupportedDatabaseError` on SQLite/MySQL/MariaDB
    when `rls: :require`), attaches to `db` via `db.extend(SequelExtension)` (when
    `install_extension: true`), and calls `runtime.attach_enforcer(self)`. `Enforcer#detach`
    detaches from both `db` and `runtime` (ownership-checked, never disconnecting `db`).
  - `Mankai::Tenancy::SQL.enforcer(gateway: "db.gateway", **options)` returns a factory responding
    to `#call(runtime:, container:, instrumenter:)` for `ProviderSource` (validating static options
    eagerly, and eagerly validating `rls:` if `gateway:` is already a concrete `Sequel::Database`).
  - **Slice sharing guard:** If a slice configures a pre-built `config.enforcer` whose
    `enforcer.runtime` is non-nil without passing the matching `config.runtime` (e.g.
    `config.runtime = Hanami.app["tenancy"]`), `ProviderSource#start` raises `ConfigurationError`
    rather than silently wiring a new `Runtime` whose `@token` the shared `Enforcer` will never see.
- **`enforced_context` & `skip_enforcer:`:** Both `with_tenant(..., skip_enforcer: false)` and
  `without_tenant(reason: nil, skip_enforcer: false)` accept `skip_enforcer:`. `Runtime` compares
  `previous_ctx.enforced_context` and `new_ctx.enforced_context` (mapping `enforced: false` to
  `Context::NONE`) and invokes `@enforcer.on_context_change` only when effective enforced contexts
  differ. During `mankai-workflows` replay, `workflow_interceptor` uses `skip_enforcer: true` (zero
  SQL calls under `CallGuard`); an inner `local_activity` enters `activity_interceptor` with
  `skip_enforcer: false`, applying `set_config` on entry and resetting back to `Context::NONE`
  (`""`) on exit before returning to workflow replay.

*Alternative considered:* `Thread.current.thread_variable_get` (breaks Fiber-based servers like
Falcon/Async) or a global `Mankai::Tenancy.current` singleton (violates Principles #1 and #2).

### 4. Rack 3 & Hanami 3 Middleware Mounting & Resolver Security

- **Mounting contract (`Rack::Builder#use` & Hanami 3 `Stack#resolve_middleware_class`):**
  - `Middleware.new(app, runtime:, resolver:, require_tenant: true, exempt_paths: [], exempt_mode: :none, on_failure: nil, instrumenter: nil)` works directly in any Rack 3 stack.
  - `container["tenancy.middleware"]` registers a `Middleware::Factory` implementing **both**
    `#new(app)` and `#call(app)` (`alias call new`). Hanami 3's `Stack#resolve_middleware_class`
    requires `spec.respond_to?(:call)` before handing the object to `Rack::Builder#use`, which then
    calls `#new(app)`.
  - For Hanami's `config/app.rb` (where `config.middleware.use` executes at class-definition time
    before providers start), `Middleware.new(app, container: -> { Hanami.app }, key: "tenancy.middleware")`
    lazily resolves the `Middleware::Factory` on the first request without triggering eager boot
    (Principle #9), caching the bound instance under a `Mutex`.
- **`RACK_ENV_KEY` (`"mankai.tenant"`) hygiene:**
  - On `Success(tenant)`: `env[RACK_ENV_KEY] = tenant` MUST remain set after `@app.call(env)` returns
    so Rack full-hijack endpoints (`mankai-sockets`) can read `request.env[RACK_ENV_KEY]` on
    executor threads.
  - On `exempt_paths` and `require_tenant: false` `:missing` paths: `env.delete(RACK_ENV_KEY)` runs
    before `@app.call(env)` so spoofed/stale values never pass through.
- **`SCRIPT_NAME` / `PATH_INFO` restoration:** `Middleware#call` snapshots both before invoking
  the resolver and restores them in `ensure` even if the resolver or downstream app fails.
- **`on_failure` callback:** `#call(reason, request)` returning Rack 3 `[status, headers, body]`.
  Default returns `content-type: "text/plain; charset=utf-8"` with generic bodies (`:missing` ->
  `400 "tenant_required"`, `:not_found`/`:deleted` -> `404 "tenant_not_found"`, `:suspended` ->
  `403 "tenant_unavailable"`, `:invalid`/`:ambiguous` -> `400 "invalid_tenant"`).
- **Host extraction & `Composite(:strict)` safety:**
  - `Resolvers::HostExtractor` reads `request.env["HTTP_HOST"]` directly when
    `trust_forwarded_host: false` (never `Rack::Request#host`, which prefers `X-Forwarded-Host`!).
    When `trust_forwarded_host: true`, reads leftmost comma-separated `HTTP_X_FORWARDED_HOST`
    entry, falling back to `HTTP_HOST`. Rejects whitespace, `@` userinfo, commas in `HTTP_HOST`,
    control chars, and invalid ports as `Failure(:invalid)`; handles IPv6 `[::1]:3000` cleanly.
  - `Subdomain` returns `Failure(:missing)` for non-matching hosts and apex domains matching
    `base_domains:`.
  - `CustomDomain` `ignore_domains:` matches exact domains AND subdomains (`*.domain`), returning
    `Failure(:missing)`, so `Composite([Subdomain(base_domains: ["app.example.com"]), CustomDomain(ignore_domains: ["app.example.com"])], strategy: :strict)` works without false `:ambiguous` rejections.

### 5. PostgreSQL RLS Mechanics & Sequel 5.111 Integration

- **Transaction-local `set_config` via Sequel DSL (zero `Sequel.lit`):**
  - Uses `db.get(Sequel.function(:set_config, @setting, value, true))` (Sequel-escaped SQL,
    `is_local = true`). PostgreSQL reverts transaction-local GUCs automatically on `COMMIT`,
    `ROLLBACK`, or `ROLLBACK TO SAVEPOINT`, making it safe under Sequel connection pooling, Puma
    threads, and PgBouncer transaction pooling.
  - **Dual-GUC synchronization when `bypass_setting:` is configured:** Every `apply_current_context!`
    and `on_context_change` ALWAYS writes BOTH GUCs so a mid-transaction `without_tenant -> with_tenant`
    or `without_tenant -> none` transition NEVER leaves `bypass_setting = 'on'` active:
    - `:tenant` -> `set_config(setting, tenant.id, true)` AND `set_config(bypass_setting, "", true)`
    - `:bypass` -> `set_config(setting, "", true)` AND `set_config(bypass_setting, "on", true)`
    - `:none` -> `set_config(setting, "", true)` AND `set_config(bypass_setting, "", true)`
- **Fail-closed policy expression (`RLS.enable` / `RLS.disable`):**
  - Signature: `RLS.enable(db, table, column: :tenant_id, setting: "app.tenant_id", column_type: :text, policy_name: :"#{table}_tenant_isolation", bypass_setting: nil, if_supported: false)` and `RLS.disable(db, table, policy_name: :"#{table}_tenant_isolation", if_supported: false)`.
  - Uses `ENABLE ROW LEVEL SECURITY`, `FORCE ROW LEVEL SECURITY`, `DROP POLICY IF EXISTS`, and
    `CREATE POLICY ... FOR ALL USING (...) WITH CHECK (...)` comparing `"<column>"` against
    `NULLIF(current_setting('<setting>', true), '')` (plus allowlisted `::uuid`/`::bigint`/`::integer`
    cast when specified).
- **Per-instance `SequelExtension` (`db.extend(SequelExtension)`, zero global monkey patching):**
  - **Module-level internal guard (`SequelExtension.without_transaction_guard { ... }`):** Sets
    `Fiber[APPLYING_KEY] = true` (restoring previous value in `ensure`). Used by `SQL::Store` and
    `Verifier` (which only hold `db`, not an `Enforcer`) so shared-DB registry/catalog queries and
    savepoints never fail with `TransactionRequiredError` under `outside_transaction: :raise` and
    skip redundant `set_config` calls.
  - **`transaction(opts = Sequel::OPTS, &block)`:**
    1. If `opts[:retry_on]` or `Fiber[APPLYING_KEY]`, pass directly to `super(opts, &block)` without
       wrapping (Sequel's retry loop recursively invokes `transaction` without `:retry_on`,
       applying our hook exactly once per attempt).
    2. Otherwise, wrap `&block` inside `super(opts)`: check `in_transaction?(server: opts[:server])`
       first (so `skip_transaction: true` and `savepoint: :only` outside a transaction are skipped
       cleanly), then call `enforcer.apply_current_context!(self, server: opts[:server])` under
       `SequelExtension.without_transaction_guard` before yielding.
  - **`execute(sql, opts = Sequel::OPTS, &block)`:**
    1. When attached, not under `Fiber[APPLYING_KEY]`, `!in_transaction?(server: opts[:server])`,
       and context requires RLS enforcement (`mode == :tenant`, or `mode == :bypass` with
       `bypass_setting`):
       - `outside_transaction: :wrap` (default): wraps `super` in `transaction(server: opts[:server]) { super }`.
       - `outside_transaction: :raise`: raises `TransactionRequiredError`.
    2. Rescues `Sequel::DatabaseError`, checks PostgreSQL SQLSTATE `42501` (or RLS policy error
       message), emits `mankai.tenancy.rls.violation` notification (table name if parseable,
       error class, tenant_id), and re-raises unchanged.
  - **Mid-transaction `on_context_change` across shards & `25P02` safety:**
    - Iterates `db.servers` and applies `set_config` on every server `s` where
      `db.in_transaction?(server: s)` is true.
    - Before restoring GUCs during exception unwind (`unwinding: true`), checks PG connection
      `transaction_status == PG::PQTRANS_INERROR` (when available) AND rescues
      `Sequel::DatabaseError` with SQLSTATE `25P02` so the original error is NEVER masked by
      `PG::InFailedSqlTransaction`.
  - **Ownership-safe detach:** `SequelExtension` stores its enforcer behind a `Mutex`.
    `Enforcer#detach` clears it only if `db.mankai_tenancy_enforcer.equal?(self)` and never
    disconnects `db`.

### 6. Database Schema for Built-in SQL Store (`mankai-tenancy-sql`)

Tables use `table_prefix` (default `"tenancy_"`, validated against `/\A[a-z_][a-z0-9_]*\z/`):

| Table | Key columns & constraints |
|---|---|
| `tenancy_tenants` | `id` `String` (size 128) PK; `slug` `String` (size 128, nullable, unique index); `status` `String` (size 32, null: false, default `"active"`); `metadata` `String` (`text: true, null: false` — no SQL `DEFAULT`, always written as `"{}"` in Ruby so MySQL 9/26 never fails with `ERROR 1101`); `created_at` `DateTime`/`datetime(6)` (null: false); `updated_at` `DateTime`/`datetime(6)` (null: false); index `(status, id)` |
| `tenancy_domains` | `domain` `String` (size 255) PK; `tenant_id` `String` (size 128, null: false, FK -> `tenancy_tenants.id` on_delete: `:cascade`, index); `verified_at` `DateTime`/`datetime(6)` (nullable); `created_at` `DateTime`/`datetime(6)` (null: false) |

- Note on MySQL/MariaDB collation: default `utf8mb4` collations compare `VARCHAR` PKs
  case-insensitively; `mankai-id` generated IDs (`tnt_...`) are strictly lowercase, and apps using
  custom mixed-case IDs on MySQL/MariaDB should be aware of case-insensitive PK uniqueness (or use
  binary collation in their app migration).
- Unique conflict writes wrap in a savepoint (`db.transaction(savepoint: true)`) on PostgreSQL so
  duplicate `id`/`slug`/`domain` never aborts a caller's outer transaction.
- `tenancy_tenants` and `tenancy_domains` intentionally do **not** have RLS enabled.

### 7. Application-Level Scoping (`ScopedDataset` & `ScopedRelation`)

- **`ScopedDataset` (`Mankai::Tenancy::SQL.scope(dataset, runtime:, column: :tenant_id)`):**
  - Captures `table = dataset.first_source_alias`, `column` (symbol & string forms), and expected
    context (`@mode`, `@tenant_id`). Raises `TenantMissingError` immediately if `mode == :none`.
    When `mode == :bypass`, returns a bypass-checked `ScopedDataset` (`@mode = :bypass`) that passes
    reads/writes through unscoped while still re-checking on execution that `runtime.context.mode == :bypass`
    (preventing a dataset obtained inside `without_tenant` from being smuggled outside).
  - **Execution-time consistency check:** Every terminal read/write checks that `@runtime.context`
    still matches `@mode` and `@tenant_id` (raising `TenantMissingError` or `TenantSwitchError` if
    a `ScopedDataset` was smuggled across a tenant switch or out of `with_tenant`/`without_tenant`).
  - **Chainable preservation:** `where`, `exclude`, `order`, `reverse`, `limit`, `offset`, `select`,
    `select_append`, `returning`, `insert_conflict`, `on_duplicate_key_update`, `for_update`,
    `join`, `left_join`, `distinct` ALL return a wrapped `ScopedDataset` (never unwrapping to a
    raw `Sequel::Dataset`).
  - **Write guards:**
    - `insert(hash)` / `multi_insert(hashes)`: checks key presence via `hash.key?(col_sym)` and
      `hash.key?(col_str)`; rejects conflicting keys, `nil`, `false`, or mismatched IDs with
      `TenantMismatchError`; stamps `col_sym => @tenant_id` when absent.
    - `insert(cols, vals)` / `import(cols, rows)`: inspects `cols` (symbol or string); if `column`
      present, validates every row's slot equals `@tenant_id` (else `TenantMismatchError`); if
      absent, appends `col_sym` and `@tenant_id`.
    - `update(hash)`: requires a `Hash` (raising `UnsupportedOperationError` for raw expressions),
      rejects any key setting `column` to `nil`, `false`, or `!= @tenant_id` with
      `TenantMismatchError`, and scopes `WHERE table.column = ?`.
    - `delete`: scopes `WHERE table.column = ?`.
- **`ScopedRelation` (opt-in mixin for `ROM::SQL::Relation` / `Hanami::DB::Relation`):**
  - Because `ROM::SQL::Relation` subclasses use `Dry::Initializer` (not `Deps[...]`), apps inject
    `Deps["tenancy"]` in their `Hanami::DB::Repo` and pass `runtime:` explicitly:
    ```ruby
    class Projects < DemoApp::DB::Relation
      include Mankai::Tenancy::SQL::ScopedRelation
      schema :projects, infer: true
    end

    class ProjectRepo < DemoApp::DB::Repo
      include Deps["tenancy"]

      def all_for_current_tenant
        projects.tenant_scoped(runtime: tenancy).to_a
      end

      def create(attrs)
        safe = projects.tenant_attributes(attrs, runtime: tenancy)
        projects.changeset(:create, safe).commit
      end
    end
    ```
  - `tenant_scoped(runtime:, column: :tenant_id)`: raises `TenantMissingError` when `:none`, returns
    `self` when `:bypass`, returns `where(Sequel.qualify(name.dataset, column) => runtime.current_id!)` when `:tenant`.
  - `tenant_attributes(attrs, runtime:, column: :tenant_id)`: validates/stamps `column` with the
    exact same `TenantMismatchError` / `TenantMissingError` rules as `ScopedDataset#insert`
    (returning a duped hash without mutating `attrs`).

### 8. Provider Settings, Cross-Gem Wiring & CLI

`Dry::System.register_provider_source(:tenancy, group: :mankai_tenancy, source: ProviderSource)`

| Setting | Default | Notes |
|---|---|---|
| `store` | `nil` | `:memory`, store object, factory `#call(container)`, or container key String |
| `resolver` | `nil` | direct `#call(request)` resolver OR keyword factory accepting any subset of `store:`, `runtime:`, `container:` (detected via `Method#parameters` `:key`/`:keyreq`/`:keyrest` on `#call`) |
| `enforcer` | `nil` | enforcer object (must match `config.runtime` if pre-bound, else raises `ConfigurationError`) or factory `#call(runtime:, container:, instrumenter:)` (e.g. `SQL.enforcer(...)`) |
| `verifier` | `nil` | verifier object or factory `#call(container:, instrumenter:)` (e.g. `SQL.verifier(...)`) |
| `runtime` | `nil` | optional shared `Runtime` (for slices sharing app tenancy without ownership) |
| `require_tenant` | `true` | fail-closed default for middleware, jobs, workflows |
| `allow_bypass` | `true` | allows `without_tenant` and bypass jobs/workflows; set `false` to raise `BypassDisabledError` |
| `allow_inactive` | `false` | allow `:suspended`/`:deleted` tenants in background integrations |
| `exempt_paths` | `[]` | Array of exact path Strings or Regexps for `Middleware` |
| `exempt_mode` | `:none` | `:none` or `:bypass` for exempt HTTP paths |
| `on_failure` | `nil` | optional `#call(reason, request)` Rack 3 error responder |
| `id_delimiter` | `"_"` | delimiter for `tnt` ULIDs, restricted to `/\A[A-Za-z0-9._-]{0,8}\z/` so generated IDs always satisfy `Tenant#id` |
| `system_jobs` | `[]` | Array of job key Strings/Regexps (e.g. `/\Amankai\.workflows\./`) exempt from tenant stamping even when a tenant is active |
| `system_workflows` | `[]` | Array of workflow type Strings/Regexps stamped with `"tenant_bypass" => true` at start even when a tenant is active |
| `logger_key` | `"logger"` | container key for optional logger |
| `notifications_key` | `"notifications"` | container key for optional `dry-monitor` bus |
| `clock` | `-> { Time.now.utc }` | injectable UTC clock |

Registered container keys: `"tenancy"` (`Runtime`), `"tenancy.jobs_middleware"`
(`Integrations::Jobs`), `"tenancy.workflows"` (`Integrations::Workflows`), `"tenancy.sockets"`
(`Integrations::Sockets`), plus `"tenancy.middleware"` (`Middleware::Factory`, when `resolver` set),
`"tenancy.store"` (when `store` set), `"tenancy.enforcer"` (when `enforcer` set), and
`"tenancy.verifier"` (when `verifier` set).

Notification events (`Instrumenter::EVENTS = %w[resolve scope.enter bypass rls.set rls.violation verify].freeze`):
- `mankai.tenancy.resolve`: `{duration_ms:, source:, outcome:, tenant_id:}` (emitted by `Middleware`)
- `mankai.tenancy.scope.enter`: `{tenant_id:, source:}` (emitted by `Runtime#with_tenant`)
- `mankai.tenancy.bypass`: `{reason:, source:}` (emitted by `Runtime#without_tenant`)
- `mankai.tenancy.rls.set`: `{setting:, active:, bypassed:}` (emitted by `SQL::Enforcer`)
- `mankai.tenancy.rls.violation`: `{error_class:, sqlstate:, table:, tenant_id:}` (emitted by `SequelExtension#execute` on PG `42501`)
- `mankai.tenancy.verify`: `{ok:, database_type:, checked_tables:, issues_count:}` (emitted by `SQL::Verifier#call`)

Cross-gem wiring:
- **`mankai-jobs`:** pass `target["tenancy.jobs_middleware"]` to BOTH `config.enqueue_middleware`
  and `config.middleware`. Jobs matching `system_jobs:` skip tenant stamping at enqueue *even when
  a tenant is active* (preventing workflow engine tasks from receiving app tenant RLS before
  `workflow_interceptor` runs).
- **`mankai-workflows`:** register `wf_t = target["tenancy.workflows"]` -> `wf_t.client_interceptor`,
  `wf_t.workflow_interceptor`, `wf_t.activity_interceptor`.
  - Because `mankai-workflows`' `ActivityRunner` does not pass `workflow_type:` on regular
    activities (`ctx.workflow_type == nil`), `client_interceptor` stamps
    `metadata["tenant_bypass"] = true` on `:start`, `:signal_with_start`, and `:retry` when
    `ctx.workflow_type` matches `system_workflows:` (taking precedence even when a tenant is active)
    OR when `runtime.bypassed?` with `allow_bypass: true`. `mankai-workflows` propagates
    `WorkflowStarted` metadata automatically to workflow tasks, regular activities, `local_activity`,
    `start_child`, and `continue_as_new`.
  - `workflow_interceptor` binds pure Fiber context via `skip_enforcer: true` (`with_tenant` or
    `without_tenant`) so `CallGuard` sees zero DB/IO calls; `activity_interceptor` binds enforced
    `with_tenant` or `without_tenant` (handling `"tenant_bypass" => true` cleanly even when
    `ctx.workflow_type == nil`).
  - Non-start client ops (`:signal`, `:update`, `:query`, `:describe`, `:list`, etc.) pass through;
    apps needing strict tenant isolation on client ops should prefix workflow IDs with tenant ID or
    filter `list` via a declared `tenant_id` search attribute. Note: `mankai-workflows` does not
    invoke `workflow_interceptors` during `Client#query` or `validate_update`.
- **`mankai-cache`:** wrap any store in `Integrations::ScopedCacheStore.new(store:, runtime:)`.
- **`mankai-sockets`:** wrap `config.authenticator` with `target["tenancy.sockets"].wrap_authenticator(inner)`
  (raising `TenantMissingError` when `request.env[RACK_ENV_KEY]` is absent/inactive so
  `mankai-sockets`' `Authentication` returns `CloseCode::UNAUTHORIZED` even if `allow_anonymous: true`),
  use `ScopedBroadcaster` / `scoped_stream`, and wrap channel hooks in `with_subscription_tenant`.
- **Auth middleware ordering:** Mount `Middleware` *before* auth for subdomain/domain/header/path
  tenancy, or *after* session/auth middleware for `Resolvers::Session` / authenticated-principal
  resolvers.
- **CLI:**
  - `hanami tenancy install [--backend=sql] [--table-prefix=tenancy_] [--migration-dsl=ROM::SQL]`
    (exits `0` on success, `1` on missing SQL adapter or invalid flags; never edits existing app files).
  - `hanami tenancy verify [--provider=tenancy]` (prepares app, resolves `"#{provider}.verifier"`,
    prints report & remediation SQL, exits `0` when `report.ok?`, `1` on any issue or missing verifier).

### 9. RLS Verification & PostgreSQL Test Setup

- `SQL.verifier(gateway: "db.gateway", tables:, setting: "app.tenant_id", bypass_setting: nil, rls: :require, logger_key: "logger", notifications_key: "notifications")` builds `Verifier`.
- `VerificationReport = Data.define(:ok, :database_type, :role_checks, :table_checks, :issues)`
  with `#ok?`; each issue is `VerificationIssue = Data.define(:code, :target, :message, :remediation)`.
- On non-PostgreSQL databases (`sqlite`, `mysql`, `mariadb`), `Verifier#call` NEVER raises
  `UnsupportedDatabaseError`: under `rls: :require` it returns `VerificationReport(ok: false, issues: [VerificationIssue(code: :unsupported_database, ...)])`; under `rls: :application_only` it returns `VerificationReport(ok: true, issues: [])`.
- On PostgreSQL, queries `current_user` via `db.fetch("SELECT current_user").single_value`
  (constant SQL, zero `Sequel.lit`; note `Sequel.function(:current_user)` emits invalid PostgreSQL
  syntax `current_user()`).
- Checks `pg_roles` (`rolsuper`, `rolbypassrls`), `pg_class`+`pg_namespace` (`relrowsecurity`,
  `relforcerowsecurity`), and `pg_policies`: requires at least one active policy referencing
  `setting` with non-null `qual` and `with_check`, AND flags any **additional permissive policy**
  (`permissive == "PERMISSIVE"`) on that table whose `qual` or `with_check` does not reference
  `setting` (since PostgreSQL ORs permissive policies, an extra `USING (true)` policy silently
  defeats RLS!).
- Never runs inside `ProviderSource#start` (Principle #9).
- **Non-superuser PostgreSQL test role:** Default `postgres` superuser silently bypasses RLS. Both
  `mankai-tenancy-sql` and `examples/demo_app` PostgreSQL RLS specs MUST connect as a dedicated
  `NOSUPERUSER NOBYPASSRLS` role (`mankai_rls_app`) to verify genuine enforcement, while separately
  testing that `Verifier` fails against the superuser role.

## Risks / Trade-offs

- **[Auto-wrapping queries (`outside_transaction: :wrap`) adds one `BEGIN`/`set_config`/`COMMIT` per standalone read]** → Mitigate by documenting `tenancy.transaction { ... }` for multi-query actions/operations and providing `outside_transaction: :raise` for strict explicit transactions.
- **[Bypass GUC (`bypass_setting:`) could be flipped under arbitrary SQL injection]** → Mitigate by defaulting `bypass_setting: nil`, clearing `bypass_setting` to `""` on every `:tenant`/`:none` transition, and documenting that a separate non-RLS / bypass DB role is stronger than a session-writable GUC.
- **[`mankai-jobs` transactional jobs & `mankai-workflows` `local_activity` run inside already-open DB transactions]** → Mitigate via `Context#enforced_context` + `Enforcer#on_context_change` across `db.servers` with `PQTRANS_INERROR`/`25P02`-safe unwind.
- **[`mankai-sockets` runs `authenticator` on an executor thread without Rack Fiber storage]** → Mitigate by preserving `env[RACK_ENV_KEY]` on `Success` and raising `TenantMissingError` when missing/inactive inside `wrap_authenticator`.
- **[PostgreSQL superuser in Docker/CI silently bypasses RLS]** → Mitigate by executing RLS integration specs under a `NOSUPERUSER NOBYPASSRLS` role and verifying superuser detection in `Verifier`.
- **[SQLite/MySQL/MariaDB lack native RLS]** → Mitigate by defaulting `rls: :require` (`UnsupportedDatabaseError` unless `rls: :application_only` is configured) and shipping full 4-DB `ScopedDataset` / `ScopedRelation`.

## Migration Plan

1. Add `mankai-tenancy` (and `mankai-tenancy-sql` if using SQL store/RLS) to `Gemfile`.
2. Optional (if using built-in tenant registry): run `hanami tenancy install` and `hanami db migrate`.
3. Add indexed `tenant_id` columns to tenant-scoped tables, backfill, add `NOT NULL`, and run `Mankai::Tenancy::SQL::RLS.enable(db, :table)` in a migration.
4. Provision a `NOSUPERUSER NOBYPASSRLS` PostgreSQL application role separate from the migrator role.
5. Register the `:tenancy` provider, mount `Mankai::Tenancy::Middleware` (lazy container form in `config/app.rb` or route-scoped `use Hanami.app["tenancy.middleware"]`), and wire jobs/workflows/cache/sockets integrations.
6. Run `hanami tenancy verify` in CI and deploy pipelines.
7. Rollback: run `RLS.disable` in down migration (and/or remove middleware/provider); built-in store migration's `down` drops `tenancy_domains` then `tenancy_tenants` cleanly.
