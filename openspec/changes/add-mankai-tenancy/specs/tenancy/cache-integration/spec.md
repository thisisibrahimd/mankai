# Spec Delta

## Purpose

Defines `ScopedCacheStore`, a zero-hard-dependency `Mankai::Cache::Store` wrapper that isolates
cache entries per tenant with collision-free key prefixing and prevents cross-tenant `clear`.

## ADDED Requirements

### Requirement: Collision-free tenant key namespacing
`Mankai::Tenancy::Integrations::ScopedCacheStore` SHALL wrap any object implementing the
`Mankai::Cache::Store` contract (`read`, `write`, `delete`, `update`, `read_multi`, `write_multi`,
`delete_multi`, `clear`, `cleanup`, `close`) and prefix every key with
`"t:#{tenant_id.bytesize}:#{tenant_id}:"` before delegating, stripping the prefix from returned
`read_multi` result hashes.

#### Scenario: Identical keys in different tenants never collide
- **WHEN** tenant `acme` writes `"dashboard:stats"` with `"A"` and tenant `globex` writes
  `"dashboard:stats"` with `"B"` through the same `ScopedCacheStore`
- **THEN** `acme` reads `"A"`, `globex` reads `"B"`, and `read_multi(["dashboard:stats"])` returns
  `{"dashboard:stats" => "A"}` for `acme`

#### Scenario: Multi-key operations preserve original keys
- **WHEN** `write_multi({"k1" => "v1", "k2" => "v2"}, expires_at: nil)` and
  `delete_multi(["k1", "k2"])` are called inside `with_tenant(acme)`
- **THEN** every key is prefixed before delegating to the underlying store and `delete_multi`
  deletes only `acme`'s entries

### Requirement: Fail-closed unset context and bypass namespace
When no tenant is active (`mode == :none`), `ScopedCacheStore` SHALL raise
`Mankai::Tenancy::TenantMissingError` on `read`, `write`, `delete`, `update`, and `*_multi`. When
inside `without_tenant` (`mode == :bypass`), it SHALL use the reserved prefix `"_global:"` if
`allow_bypass_namespace: true` (default) or raise `TenantMissingError` if `false`.

#### Scenario: Reading cache without a tenant fails closed
- **WHEN** `scoped_store.read("k1")` is called outside any tenant or bypass scope
- **THEN** `Mankai::Tenancy::TenantMissingError` is raised without touching the underlying store

### Requirement: Cross-tenant clear protection
Calling `ScopedCacheStore#clear` while a tenant is active (`mode == :tenant`) SHALL raise
`Mankai::Tenancy::UnsupportedOperationError` so one tenant cannot wipe another tenant's cache
entries; under `mode == :none` (without `allow_global_clear: true`), `clear` SHALL raise
`TenantMissingError`. `clear` SHALL delegate only when `mode == :bypass` or `allow_global_clear: true`.
`cleanup(now)` and `close` SHALL delegate directly.

#### Scenario: Calling clear under tenant scope raises instead of wiping other tenants
- **WHEN** `scoped_store.clear` is called inside `with_tenant(acme)`
- **THEN** `Mankai::Tenancy::UnsupportedOperationError` is raised and `globex`'s entries remain
  intact
