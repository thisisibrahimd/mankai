# Spec Delta

## Purpose

Defines the pluggable `Store` interface for tenant and custom-domain lookup/management, the
thread-safe in-memory store, and support for custom app-owned tenant repositories.

## ADDED Requirements

### Requirement: Tenant store contract and pagination
A store implementing `Mankai::Tenancy::Store` SHALL provide `find(id)`, `find_by_slug(slug)`,
`find_by_domain(domain, verified_only: true)`, `create(tenant)`, `update(id, slug:, status:, metadata:)`,
`list(status: nil, limit: 100, cursor: nil)`, `add_domain(tenant_id, domain, verified: false)`,
`verify_domain(tenant_id, domain)`, and `remove_domain(tenant_id, domain)`. `list` SHALL order by
`id ASC` (max `limit` 1000) and return `Page` with `next_cursor: nil` on an exact-boundary last page.

#### Scenario: Creating, updating, and looking up a tenant
- **WHEN** `store.create(tenant)` succeeds with `slug: "acme"` and `store.update(tenant.id, status: :suspended)` runs
- **THEN** `store.find(tenant.id)` and `store.find_by_slug("ACME")` return the updated `Tenant`
  with its original `slug` and `metadata` preserved
- **AND** creating a duplicate ID returns `Failure(:already_exists)` and a duplicate slug returns
  `Failure(:slug_taken)`

#### Scenario: Paginated tenant listing on exact boundary
- **WHEN** `store.list(status: :active, limit: 2)` is called with exactly 2 active tenants
- **THEN** it returns `Page.new(items: [t1, t2], next_cursor: nil)` ordered by `id ASC`

### Requirement: Verified custom domain management
Domain operations SHALL normalize hostnames to lowercase without a trailing dot and validate DNS
hostname syntax (returning `Failure(:invalid)` otherwise). `add_domain`, `verify_domain`, and
`remove_domain` SHALL return `Success(normalized_domain)` or `Failure(:not_found | :already_exists | :domain_taken | :invalid)`.
`find_by_domain(domain, verified_only: true)` SHALL return `nil` for unverified domains.

#### Scenario: Unverified, duplicate, and cross-tenant domain rules
- **WHEN** `store.add_domain(tenant_a.id, "App.Acme.Example.", verified: false)` succeeds
- **THEN** it returns `Success("app.acme.example")`, `find_by_domain("app.acme.example")` returns
  `nil`, re-adding for `tenant_a` returns `Failure(:already_exists)`, and adding for `tenant_b`
  returns `Failure(:domain_taken)`
- **AND** after `verify_domain(tenant_a.id, "app.acme.example")` returns `Success("app.acme.example")`,
  `find_by_domain("app.acme.example")` returns `tenant_a`

### Requirement: Thread-safe Memory store
`Mankai::Tenancy::Stores::Memory` SHALL guard all mutable state with a `Mutex`, never invoke
callbacks while holding the lock, return immutable `Tenant` and `Page` values, and support
deterministic `clock:` injection for timestamps.

#### Scenario: Concurrent creates with duplicate slugs
- **WHEN** two threads concurrently call `memory_store.create` with the same `slug`
- **THEN** exactly one returns `Success(Tenant)` and the other returns `Failure(:slug_taken)`

### Requirement: Custom read-only lookup adapters
`Runtime` and resolvers SHALL accept plain Ruby store objects implementing only the lookup methods
needed by the configured resolvers (`find`, `find_by_slug`, and/or `find_by_domain`), returning
`Tenant` or `nil`, without requiring subclassing or `tenancy_tenants` SQL tables.

#### Scenario: Using a custom organization repository adapter
- **WHEN** an app configures `config.store = custom_lookup` implementing `find` and `find_by_slug`
- **THEN** `Runtime#with_tenant(id)` and `Resolvers::Subdomain` resolve tenants through it without
  requiring `tenancy_tenants` SQL tables
