# Proposal

## Why

Multi-tenant Hanami 3 SaaS applications currently build tenant resolution, context propagation,
database isolation, and PostgreSQL Row-Level Security (RLS) by hand across HTTP requests,
background jobs, durable workflows, caches, and WebSockets. Hand-rolled implementations routinely
suffer from silent cross-tenant leaks: session-level `SET` leaking across connection pool
checkouts, table owners or `SUPERUSER`/`BYPASSRLS` roles silently bypassing RLS, missing
`WITH CHECK` clauses allowing cross-tenant writes, cache key collisions, or background jobs
executing without a tenant scope.

`mankai-tenancy` and `mankai-tenancy-sql` give Hanami apps explicit, fail-closed, container-injected
multi-tenancy with first-class PostgreSQL RLS enforcement and cross-gem propagation—while keeping
single-tenant apps completely decoupled from tenancy.

## What Changes

- **New gem `mankai-tenancy`** (storage-agnostic, zero Hanami runtime dependency):
  - **Immutable value objects & IDs:** `Tenant`, `Context`, `Page` (`Data.define`), and `tnt_`-prefixed
    lowercase ULIDs via `mankai-id`.
  - **Container-injected `Runtime` (`Deps["tenancy"]`):** Fiber-local, immutable-map context scoping
    (`with_tenant`, `without_tenant`, `current`, `current!`, `current_id`, `current_id!`,
    `transaction`) with zero globals, strict nested tenant-switch protection (`TenantSwitchError`),
    inactive-tenant guards, and explicit bypass controls.
  - **Pluggable `Store` contract & `Stores::Memory`:** tenant CRUD, slug/domain lookup, verified
    custom domains, and support for custom app-owned tenant stores (such as an existing
    `organizations` repository).
  - **Rack 3 middleware & composable resolvers:** `Subdomain` (explicit `base_domains` allowlist,
    reserved subdomains, safe host handling), `CustomDomain` (verified domains only), `Header`,
    `Path`, `Session`, `Composite` (default `:strict` ambiguity rejection), and custom callables,
    plus `exempt_paths`, `RACK_ENV_KEY` propagation, and generic fail-closed HTTP responses.
  - **Zero-hard-dependency Mankai integrations:**
    - `mankai-jobs`: dual enqueue + perform middleware stamping/restoring `metadata["tenant_id"]`,
      `system_jobs` allowlist, and mid-transaction RLS sync for `transactional: true` jobs.
    - `mankai-workflows`: client, workflow (read-only, `CallGuard`-safe), and activity interceptors
      (covering regular and local activities, child workflows, and continue-as-new).
    - `mankai-cache`: `ScopedCacheStore` implementing `Mankai::Cache::Store` with collision-free
      length-prefixed tenant keys and tenant-safe `clear` protection.
    - `mankai-sockets`: `request.env`-bridged authenticator wrapper, tenant-scoped `Identity`,
      `Stream`/`Broadcaster` scoping, and subscription channel tenant helper.
  - **Hanami provider, CLI, notifications, and testing kit:** `ProviderSource` (`from: :mankai_tenancy`),
    `hanami tenancy install` / `hanami tenancy verify`, pre-registered `mankai.tenancy.*`
    notifications, structured logging, and dual RSpec/Minitest contract helpers.
- **New gem `mankai-tenancy-sql`** (SQLite, PostgreSQL, MySQL, MariaDB):
  - **SQL tenant registry store & migrations:** `tenancy_tenants` and `tenancy_domains` tables
    using 100% Sequel DSL (zero `Sequel.lit`), UTC timestamps, idempotent guarded `up`/`down`
    migrations, and `Hanami::Diagnostics` (`MissingTables`, `RlsPolicyViolation`, `TenantMissing`).
  - **PostgreSQL RLS `Enforcer` & per-instance `SequelExtension`:** transaction-local
    `set_config(..., true)` via Sequel DSL (`is_local = true`, safe for Sequel pooling and
    PgBouncer transaction pooling), automatic transaction & mid-transaction sync with
    aborted-transaction-safe `ensure` cleanup, configurable `outside_transaction` (`:wrap` default
    or `:raise`), and explicit `:application_only` opt-in on non-PostgreSQL databases.
  - **Idempotent RLS migration helpers (`RLS.enable` / `RLS.disable`):** strict identifier
    validation, both `ENABLE` and `FORCE ROW LEVEL SECURITY`, fail-closed
    `NULLIF(current_setting(..., true), '')` `USING` + `WITH CHECK` policies, allowlisted column
    type casts, and optional explicit bypass GUC.
  - **Application-level SQL scoping & RLS `Verifier`:** 4-database table-qualified dataset/relation
    scoping with cross-tenant write guards (`TenantMismatchError`), plus PostgreSQL `pg_roles` /
    `pg_class` / `pg_policies` verification (`rolsuper`, `rolbypassrls`, `FORCE RLS`, policy
    clauses).

## Capabilities

### New Capabilities

- `tenancy/context`: immutable `Tenant`/`Context` values, `tnt_` ULIDs, Fiber-local `Runtime`
  scoping, nested switch guards, and explicit bypass rules.
- `tenancy/store-interface`: pluggable `Store` contract, `Page`, `Stores::Memory`, and custom
  app-owned tenant store adapters.
- `tenancy/resolvers`: composable Rack request resolvers (`Subdomain`, `CustomDomain`, `Header`,
  `Path`, `Session`, `Composite`) and strict ambiguity/host validation.
- `tenancy/middleware`: Rack 3 middleware lifecycle, `RACK_ENV_KEY`, `exempt_paths`, and fail-closed
  error responses.
- `tenancy/jobs-integration`: `mankai-jobs` enqueue and perform middleware, `system_jobs`
  allowlist, and transactional job coordination.
- `tenancy/workflows-integration`: `mankai-workflows` client, `CallGuard`-safe workflow, and
  activity interceptors.
- `tenancy/cache-integration`: `Mankai::Cache::Store` tenant key-scoping wrapper and safe `clear`
  behavior.
- `tenancy/sockets-integration`: `mankai-sockets` authenticator wrapper, scoped identities, streams,
  broadcaster, and channel helpers.
- `tenancy/provider`: `dry-system` provider source, five-stage lazy lifecycle, slices, and
  `hanami tenancy` CLI commands.
- `tenancy/notifications`: pre-registered `mankai.tenancy.*` events and structured secret-safe
  logging.
- `tenancy/testing`: dual RSpec/Minitest store contracts, isolation helpers, and fake clock.
- `tenancy-sql/store`: 4-database SQL tenant/domain store, idempotent migrations, and
  `Hanami::Diagnostics`.
- `tenancy-sql/rls`: PostgreSQL transaction-local `set_config` enforcer, per-instance Sequel
  extension, mid-transaction sync, and `outside_transaction` policies.
- `tenancy-sql/rls-migrations`: idempotent `ENABLE`/`FORCE ROW LEVEL SECURITY` and fail-closed
  `USING`/`WITH CHECK` policy helpers.
- `tenancy-sql/scoping-and-verification`: 4-database application-level dataset/ROM scoping and
  PostgreSQL RLS role/table/policy verification.

### Modified Capabilities

None.

## Impact

- New gems at `gems/mankai-tenancy` and `gems/mankai-tenancy-sql` (zero changes required to
  existing Mankai core or SQL gems; integrations plug into existing public hooks).
- Monorepo wiring: root `Gemfile`, `examples/demo_app/Gemfile`, root `Makefile` (`GEMS`),
  `tasks/Makefile.test`, `tasks/Makefile.lint`, `scripts/test-matrix`, `.reek.yml`,
  `.github/workflows/db-matrix.yml`, `tools/principles/checks/docs_and_repo_checks.rb`,
  `tools/principles/rubocop/rules.yml`, `tools/hardening/spec/spec_helper.rb`,
  `tools/hardening/spec/tenancy_hardening_spec.rb`, `zensical.toml`, `AGENTS.md`, and two
  RubyGems trusted publishers.
- Documentation under `docs/guides/tenancy/`, `docs/reference/tenancy/index.md`,
  `docs/reference/tenancy-sql/index.md`, `docs/explanation/`, and a route-scoped multi-tenant
  PostgreSQL RLS example in `examples/demo_app`.
