# Spec Delta

## Purpose

Defines immutable tenant and scope values, prefixed ULID generation, and the Fiber-local
container-injected `Runtime` that manages active tenant context safely across threads and fibers.

## ADDED Requirements

### Requirement: Immutable Tenant and Context values
`Mankai::Tenancy::Tenant` (`Data.define(:id, :slug, :status, :metadata)`, defaults `slug: nil, status: :active, metadata: {}`)
SHALL validate `id` (`/\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z/`), optional lowercase `slug`
(`/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/`), `status` in `%i[active suspended deleted]`, and
deep-frozen JSON-safe `metadata`. `Context` (`Data.define(:mode, :tenant, :source, :reason, :enforced)`)
SHALL expose immutable `Context::NONE` (`Context.none`).

#### Scenario: Rejecting malformed tenant IDs or colon characters
- **WHEN** `Tenant.new(id: "acme:prod")`, `Tenant.new(id: "")`, or `Tenant.new(id: "a", slug: "-bad")` is called
- **THEN** it raises `ArgumentError` without constructing a `Tenant`

#### Scenario: Preserving caller metadata hash
- **WHEN** a caller constructs `Tenant.new(id: "tnt_01jf...", metadata: opts)`
- **THEN** `tenant.metadata` is deep-frozen and `opts` remains unfrozen and unmutated

### Requirement: Prefixed ULID tenant identifiers
`Mankai::Tenancy::IDs` SHALL generate lowercase ULIDs prefixed with `tnt` and a configurable
delimiter (default `"_"` via `mankai-id`), restricting `id_delimiter` strictly to
`/\A[A-Za-z0-9._-]{0,8}\z/` so generated IDs always satisfy `Tenant#id` (rejecting characters such
as `":"` or `"/"`). It SHALL support injectable `time:` and `random:` collaborators.

#### Scenario: Generating a tenant ID and rejecting invalid delimiters
- **WHEN** `ids.generate_tenant_id` is called with default settings
- **THEN** it returns a 30-character lowercase String matching `/\Atnt_[0-9a-hjkmnp-tv-z]{26}\z/`
- **AND** `IDs.new(delimiter: ":")` raises `ArgumentError`

### Requirement: Container-injected Runtime with Fiber-local isolation
`Mankai::Tenancy::Runtime` SHALL store active `Context` values in an immutable frozen map inside
Ruby Fiber storage (`Fiber[:mankai_tenancy_contexts]`), keyed by the runtime instance identity,
restoring the previous map in an `ensure` block. No global accessors (`Mankai::Tenancy.current`)
SHALL exist.

#### Scenario: Concurrent requests and child fibers remain isolated
- **WHEN** two threads or sibling fibers run `runtime.with_tenant(a)` and `runtime.with_tenant(b)`
  concurrently, or a child fiber spawned inside `with_tenant(a)` enters `without_tenant`
- **THEN** neither thread nor the parent fiber observes the other's context, and after the block exits
  (normally or by exception) the prior context is restored

#### Scenario: Two Runtime instances do not collide
- **WHEN** two separate `Runtime` instances are active on the same Fiber
- **THEN** `runtime_a.current` and `runtime_b.current` track independent contexts

### Requirement: Tenant scoping, switch guards, and inactive checks
`Runtime#with_tenant(tenant_or_id, source: :explicit, allow_switch: false, allow_inactive: false, skip_enforcer: false)`
SHALL resolve string IDs via `store.find` when configured (raising `TenantNotFoundError` if missing),
reject non-active tenants with `InactiveTenantError` unless `allow_inactive: true`, and reject
switching to a different tenant with `TenantSwitchError` unless `allow_switch: true`.

#### Scenario: Re-entering the same tenant is idempotent
- **WHEN** code inside `with_tenant(tenant_a)` calls `with_tenant(tenant_a.id)`
- **THEN** the nested block executes with `tenant_a` without raising `TenantSwitchError`

#### Scenario: Accidental cross-tenant switch fails closed
- **WHEN** code inside `with_tenant(tenant_a)` calls `with_tenant(tenant_b)` without
  `allow_switch: true`
- **THEN** `Mankai::Tenancy::TenantSwitchError` is raised and `runtime.current` remains `tenant_a`

#### Scenario: Missing tenant on bang accessors
- **WHEN** `runtime.current!` or `runtime.current_id!` is called outside any tenant scope
- **THEN** `Mankai::Tenancy::TenantMissingError` is raised with actionable remediation text

### Requirement: Explicit bypass via without_tenant
`Runtime#without_tenant(reason: nil, skip_enforcer: false)` SHALL set `context.mode` to `:bypass`
with `tenant: nil` (`enforced: !skip_enforcer`) for the block and restore the previous context in
`ensure`. When `allow_bypass: false` is configured on the runtime, `without_tenant` SHALL raise
`Mankai::Tenancy::BypassDisabledError`.

#### Scenario: Running a cross-tenant system operation
- **WHEN** code calls `runtime.without_tenant(reason: "billing_sweep") { ... }`
- **THEN** `runtime.bypassed?` is `true`, `runtime.active?` is `false`, `runtime.current` is `nil`,
  and a `mankai.tenancy.bypass` notification is emitted with `reason: "billing_sweep"`

### Requirement: Enforcer lifecycle coordination and enforced_context
`Runtime` SHALL expose Mutex-guarded `attach_enforcer(enforcer)` and `detach_enforcer(enforcer)`.
`Context#enforced_context` SHALL return `self` when `enforced` is `true` and `Context::NONE` when
`false`. Entering or exiting a scope SHALL invoke `enforcer.on_context_change(prev_eff, next_eff, unwinding:)`
only when effective enforced contexts differ. `Runtime#transaction(**opts, &block)` SHALL delegate
to the attached enforcer or yield directly when none is attached.

#### Scenario: Nested enforced scope inside a skip_enforcer scope synchronizes cleanly
- **WHEN** outer `with_tenant(acme, skip_enforcer: true)` wraps inner `with_tenant(acme)`
- **THEN** the outer call emits zero enforcer notifications, the inner call invokes
  `on_context_change(NONE, acme)` on entry, and `ensure` invokes `on_context_change(acme, NONE)` on
  exit
