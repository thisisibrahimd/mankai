# Spec Delta

## Purpose

Defines 4-database application-level SQL/ROM dataset scoping with cross-tenant write guards and
PostgreSQL RLS verification checks inspecting roles, tables, and policies.

## ADDED Requirements

### Requirement: Application-level SQL ScopedDataset with chained write guards
`Mankai::Tenancy::SQL.scope(dataset, runtime:, column: :tenant_id)` SHALL work across all four SQL
databases. Chainable methods (`where`, `exclude`, `returning`, `insert_conflict`, `join`, etc.)
SHALL return a wrapped `ScopedDataset` and re-verify the active tenant on execution. Writes
(`insert`, `multi_insert`, `import`, `update`) SHALL check symbol and string keys, stamp `column`
on inserts when omitted, and raise `TenantMismatchError` on mismatched, `nil`, or `false` values.

#### Scenario: Chained writes and multi-row imports cannot bypass tenant guards
- **WHEN** `scoped = SQL.scope(db[:projects], runtime: runtime)` runs inside `with_tenant(acme)`
- **THEN** `scoped.where(active: true).update(tenant_id: globex.id)`,
  `scoped.returning.insert("tenant_id" => globex.id, name: "X")`,
  `scoped.insert(tenant_id: nil, name: "X")`, and `scoped.import([:name, :tenant_id], [["X", globex.id]])`
  all raise `Mankai::Tenancy::TenantMismatchError`
- **AND** calling `scoped.all` after exiting `with_tenant(acme)` raises `TenantMissingError`

#### Scenario: Unset context fails closed; without_tenant returns bypass-checked wrapper
- **WHEN** `SQL.scope(db[:projects], runtime: runtime)` is called outside any tenant scope
- **THEN** it raises `Mankai::Tenancy::TenantMissingError`
- **AND** inside `runtime.without_tenant`, it returns a bypass-checked `ScopedDataset` that passes
  reads/writes through unscoped while failing closed if executed after exiting `without_tenant`

### Requirement: Opt-in ROM and Hanami ScopedRelation mixin
`Mankai::Tenancy::SQL::ScopedRelation` SHALL provide `tenant_scoped(runtime:, column: :tenant_id)`
(returning a table-qualified filtered relation, raising `TenantMissingError` when `:none`, passing
through on `:bypass`) and `tenant_attributes(attrs, runtime:, column: :tenant_id)` (returning a
non-mutated hash stamped and validated for `changeset(:create, ...)` / `:update` with
`TenantMismatchError` on mismatched/`nil`/`false` tenant values).

#### Scenario: Hanami Repo uses ScopedRelation with injected tenancy
- **WHEN** a repo injects `Deps["tenancy"]` and calls `projects.tenant_scoped(runtime: tenancy)`
  and `projects.tenant_attributes({name: "Alpha"}, runtime: tenancy)`
- **THEN** reads filter strictly by `projects.tenant_id` and `tenant_attributes` returns a copy
  containing `tenant_id: acme.id` without mutating the caller's hash

### Requirement: PostgreSQL RLS role, table, and policy verification
`Mankai::Tenancy::SQL::Verifier` (`SQL.verifier`) SHALL return an immutable `VerificationReport`
(`ok?`, `issues` of `VerificationIssue`). Using constant SQL `SELECT current_user` and Sequel DSL
catalog queries (zero `Sequel.lit`), it SHALL fail if `current_user` has `rolsuper` or
`rolbypassrls`, if any declared table lacks `relrowsecurity` or `relforcerowsecurity`, if no policy
references `setting` in `USING` and `WITH CHECK`, or if any permissive policy omits `setting`.

#### Scenario: Superuser, BYPASSRLS, or extra permissive policy fails verification
- **WHEN** `Verifier#call` runs as a superuser/`BYPASSRLS` role, or on a table that has an extra
  `PERMISSIVE` policy with `USING (true)`
- **THEN** `report.ok?` is `false` and `report.issues` includes actionable `VerificationIssue`
  entries with remediation SQL

#### Scenario: Non-superuser role with FORCE RLS and isolated policies passes
- **WHEN** `Verifier#call` runs as a non-superuser `NOBYPASSRLS` role and every declared table was
  configured exclusively via `RLS.enable`
- **THEN** `report.ok?` is `true` and `report.issues` is empty

#### Scenario: Non-PostgreSQL database returns report rather than raising
- **WHEN** `Verifier#call` runs against SQLite, MySQL, or MariaDB
- **THEN** under `rls: :require` it returns `VerificationReport` with `ok?: false` and an
  `:unsupported_database` issue, and under `rls: :application_only` it returns `ok?: true`
