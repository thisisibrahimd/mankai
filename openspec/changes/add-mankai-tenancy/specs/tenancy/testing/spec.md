# Spec Delta

## Purpose

Defines the `mankai/tenancy/testing` helper kit supporting both RSpec and Minitest, providing
shared store contract verification, deterministic clocks, and cross-tenant isolation assertions.

## ADDED Requirements

### Requirement: Dual RSpec and Minitest store contract suites
Requiring `"mankai/tenancy/testing"` SHALL NOT autoload into production (ignored by Zeitwerk). It
SHALL provide RSpec shared examples (`"a mankai-tenancy store"` in
`lib/mankai/tenancy/testing/store_examples.rb`) and a Minitest contract module
(`Mankai::Tenancy::Testing::MinitestStoreContract`) verifying CRUD, slug/domain normalization,
verified-only domain lookups, conflict handling, pagination, and concurrent uniqueness.

#### Scenario: SQL store passes shared RSpec contract examples
- **WHEN** `mankai-tenancy-sql` includes `it_behaves_like "a mankai-tenancy store"`
- **THEN** all store contract assertions execute against the configured SQL database

### Requirement: Deterministic test helpers and isolation assertions
`Mankai::Tenancy::Testing::FakeClock` SHALL provide controllable UTC time (`now`, `advance`).
`Mankai::Tenancy::Testing::Helpers` SHALL provide `with_tenant`, `without_tenant`, and
`assert_tenant_isolated(runtime:, tenant_a:, tenant_b:, write:, read:)` (plus RSpec helper
wrapper) verifying that data written under `tenant_a` is never visible under `tenant_b` or with no
tenant active.

#### Scenario: Isolation helper catches a cross-tenant leak
- **WHEN** `assert_tenant_isolated` writes a record under `tenant_a` and `read` returns that record
  under `tenant_b`
- **THEN** it fails with a clear diagnostic naming the leaked tenant boundary
