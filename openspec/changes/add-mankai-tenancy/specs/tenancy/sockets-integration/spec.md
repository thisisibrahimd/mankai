# Spec Delta

## Purpose

Defines zero-hard-dependency `mankai-sockets` integration helpers that bridge tenant context from
the Rack upgrade request onto socket executor threads, namespace identities and streams, and scope
channel hooks.

## ADDED Requirements

### Requirement: Request-env bridged authenticator wrapper
`Mankai::Tenancy::Integrations::Sockets#wrap_authenticator(authenticator)` SHALL read `Tenant` from
`request.env[RACK_ENV_KEY]`, raise `TenantMissingError` if absent or `InactiveTenantError` if
inactive (ensuring `CloseCode::UNAUTHORIZED` even with `allow_anonymous: true`), invoke
`authenticator` inside `runtime.with_tenant(tenant, source: :socket_auth)`, and return `nil` or
`inner.with(key: "t:#{tenant.id}:#{inner.key}", value: TenantIdentity.new(tenant_id: tenant.id, value: inner.value))`.

#### Scenario: Authenticating on a socket executor thread
- **WHEN** `mankai-sockets` runs `hello` on a pooled executor thread whose Fiber storage is empty,
  with `request.env["mankai.tenant"] == acme`
- **THEN** the wrapped authenticator runs the inner authenticator inside `with_tenant(acme)` and
  returns an identity preserving `Mankai::Sockets::Identity` with key `"t:#{acme.id}:..."`

#### Scenario: Missing or inactive tenant rejects even under allow_anonymous
- **WHEN** `request.env["mankai.tenant"]` is `nil` or a suspended tenant
- **THEN** `wrap_authenticator` raises `TenantMissingError` / `InactiveTenantError` without invoking
  the inner authenticator

### Requirement: Tenant-scoped streams
`Integrations::Sockets#scoped_stream(*parts, stream_class: nil)` SHALL default `stream_class` to
the configured class or `::Mankai::Sockets::Stream` (raising `ConfigurationError` if unavailable)
and return `stream_class.of("t", runtime.current_id!, *parts)`.

#### Scenario: Building a tenant-scoped stream
- **WHEN** `sockets_helper.scoped_stream("orders", 42)` is called inside `with_tenant(acme)`
- **THEN** it returns a stream named `"t:#{acme.id}:orders:42"`

### Requirement: ScopedBroadcaster isolation
`ScopedBroadcaster.new(broadcaster:, runtime:, stream_class: nil)` SHALL require an active tenant
(`TenantMissingError` when unset), pass through streams prefixed `"t:#{tenant_id}:"`, raise
`TenantMismatchError` on streams prefixed `"t:"` for another tenant, and prefix unscoped streams
before delegating `#call(stream, data)`.

#### Scenario: ScopedBroadcaster prevents double-prefixing and cross-tenant broadcasts
- **WHEN** `scoped_broadcaster.call(stream, data)` runs inside `with_tenant(acme)`
- **THEN** an unscoped `Stream.of("orders", 42)` publishes to `"t:#{acme.id}:orders:42"`, an
  already-scoped `"t:#{acme.id}:orders:42"` is not double-prefixed, and `"t:#{globex.id}:orders:42"`
  raises `Mankai::Tenancy::TenantMismatchError`

### Requirement: Channel subscription tenant execution helper
`Integrations::Sockets#with_subscription_tenant(subscription, &block)` SHALL extract `tenant_id`
from `subscription.identity&.value` (raising `TenantMissingError` if not a `TenantIdentity`),
resolve via `store.find` when configured (raising `TenantNotFoundError` / `InactiveTenantError`
unless `allow_inactive: true`), and execute `&block` inside
`runtime.with_tenant(tenant, source: :socket_channel)` with full SQL/RLS enforcement.

#### Scenario: Channel receive executes inside connection tenant scope
- **WHEN** a channel calls `with_subscription_tenant(subscription) { ... }` during `#receive`
- **THEN** `runtime.current_id` equals the connection's `tenant_id` and clears in `ensure`
- **AND** a subscription with `nil` or non-`TenantIdentity` identity raises `TenantMissingError`
