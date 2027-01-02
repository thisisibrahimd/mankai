# Spec Delta

## Purpose

Defines idempotent, strictly validated PostgreSQL RLS DDL helpers (`RLS.enable` and
`RLS.disable`) for migrations, enforcing `FORCE ROW LEVEL SECURITY` and fail-closed `USING` plus
`WITH CHECK` policies.

## ADDED Requirements

### Requirement: Strict DDL identifier and option validation
`Mankai::Tenancy::SQL::RLS.enable` and `RLS.disable` SHALL validate `table`, `column`, and
`policy_name` against `/\A[a-z_][a-z0-9_]*\z/`, `setting` and optional `bypass_setting` against
`/\A[a-z][a-z0-9_]*\.[a-z][a-z0-9_]*\z/`, and `column_type` against the explicit allowlist
`%i[text string uuid bigint integer]`, raising `ArgumentError` on any invalid value before
executing DDL.

#### Scenario: SQL injection attempt in table or setting name is rejected
- **WHEN** `RLS.enable(db, "projects; DROP TABLE users")` or
  `RLS.enable(db, :projects, setting: "app.id'); --")` is called
- **THEN** `ArgumentError` is raised and zero SQL statements are sent to the database

### Requirement: Idempotent ENABLE, FORCE, USING, and WITH CHECK policy DDL
`RLS.enable` (defaults `column: :tenant_id`, `setting: "app.tenant_id"`, `column_type: :text`,
`policy_name: :"#{table}_tenant_isolation"`, `bypass_setting: nil`, `if_supported: false`) SHALL
run `ENABLE` and `FORCE ROW LEVEL SECURITY`, `DROP POLICY IF EXISTS`, and `CREATE POLICY ... FOR ALL`
with both `USING` and `WITH CHECK` comparing `column` to `NULLIF(current_setting('<setting>', true), '')`
(plus any allowlisted cast and optional `bypass_setting`).

#### Scenario: Table owner and non-superuser role are both enforced fail-closed
- **WHEN** `RLS.enable(db, :projects)` runs and a non-superuser role queries or inserts into
  `projects` without `app.tenant_id` set (or with an empty string `""`)
- **THEN** `SELECT` returns zero rows and `INSERT` / cross-tenant `UPDATE` fails with PostgreSQL
  RLS violation (`42501`)

#### Scenario: Running RLS.enable twice is idempotent
- **WHEN** `RLS.enable(db, :projects)` is executed twice in succession
- **THEN** both calls succeed and leave a single active policy (`projects_tenant_isolation`) with
  `ENABLE` and `FORCE` enabled

### Requirement: Reversible RLS teardown and non-PostgreSQL guard
`RLS.disable(db, table, policy_name: :"#{table}_tenant_isolation", if_supported: false)` SHALL drop
the policy (`DROP POLICY IF EXISTS`), run `NO FORCE ROW LEVEL SECURITY`, and run
`DISABLE ROW LEVEL SECURITY` on PostgreSQL. On non-PostgreSQL databases, `RLS.enable` and
`RLS.disable` SHALL raise `Mankai::Tenancy::SQL::UnsupportedDatabaseError` unless
`if_supported: true` is explicitly passed.

#### Scenario: Rolling back RLS in a down migration
- **WHEN** a migration runs `RLS.enable(db, :projects)` in `up` and `RLS.disable(db, :projects)` in
  `down`
- **THEN** after `down`, the policy is removed and `relrowsecurity` and `relforcerowsecurity` are
  both `false`
