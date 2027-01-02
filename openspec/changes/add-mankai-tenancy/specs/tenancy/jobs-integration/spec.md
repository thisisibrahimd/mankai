# Spec Delta

## Purpose

Defines the zero-hard-dependency integration between `mankai-tenancy` and `mankai-jobs` so every
enqueued job captures the active tenant and every worker restores it safely—including inside
transactional SQL jobs.

## ADDED Requirements

### Requirement: Dual enqueue and perform middleware with system_jobs precedence
`Mankai::Tenancy::Integrations::Jobs.new(runtime:, store: nil, require_tenant: true, system_jobs: [], allow_bypass: true, allow_inactive: false)`
SHALL implement `mankai-jobs` enqueue (`call(envelope)`) and perform (`call(envelope, job) { yield }`)
middleware. Jobs matching `system_jobs:` (Strings or Regexps) SHALL skip tenant stamping at enqueue
even when a tenant is active, and run in `without_tenant(reason: "system_job")` (or unscoped if
`allow_bypass: false`) on perform.

#### Scenario: Workflow engine job enqueued from a tenant request is not stamped
- **WHEN** an action inside `with_tenant(acme)` triggers `mankai.workflows.task` and
  `/\Amankai\.workflows\./` is in `system_jobs:`
- **THEN** enqueue middleware returns the envelope without stamping `"tenant_id"`
- **AND** perform middleware runs the workflow task without enabling tenant RLS on workflow tables

### Requirement: Enqueue tenant stamping and conflict checks
For non-system jobs at enqueue under `runtime.active?`, `call(envelope)` SHALL stamp
`metadata["tenant_id"] = runtime.current_id` and return `Failure(:tenant_conflict)` if a different
`"tenant_id"` or `"tenant_bypass" => true` is already present. Under `mode == :none`, it SHALL
return `Failure(:tenant_missing)` when `require_tenant: true`, or pass `envelope` through when
`false`.

#### Scenario: Conflicting tenant_id metadata is rejected at enqueue
- **WHEN** `envelope.metadata["tenant_id"]` is `"tnt_other"` while `runtime.current_id` is `acme.id`
- **THEN** `call(envelope)` returns `Failure(:tenant_conflict)` and prevents enqueueing

#### Scenario: Unscoped non-system job fails to enqueue
- **WHEN** `require_tenant: true`, no tenant is active, and `"jobs.export_report"` is not in
  `system_jobs:`
- **THEN** `call(envelope)` returns `Failure(:tenant_missing)`

### Requirement: Enqueue and perform bypass metadata handling
When enqueuing a non-system job inside `runtime.bypassed?`, `call(envelope)` SHALL stamp
`metadata["tenant_bypass"] = true` when `allow_bypass: true` (rejecting conflicting `"tenant_id"`
with `Failure(:tenant_conflict)`), or return `Failure(:tenant_missing)` when `false`. On perform,
`"tenant_bypass" => true` SHALL run inside `runtime.without_tenant(reason: "job_bypass")` (raising
`BypassDisabledError` if disabled or `TenantSwitchError` if `"tenant_id"` is also set).

#### Scenario: Bypass job runs in without_tenant and rejects conflicting metadata
- **WHEN** a job enqueued inside `without_tenant` runs on a worker with `allow_bypass: true`
- **THEN** it runs inside `runtime.without_tenant(reason: "job_bypass")`
- **AND** a job carrying both `"tenant_id"` and `"tenant_bypass" => true` raises `TenantSwitchError`

### Requirement: Fail-closed tenant restoration on job perform
For non-system jobs carrying `"tenant_id"`, perform middleware SHALL resolve the tenant via
`store.find` (if configured), reject missing/inactive tenants (`TenantNotFoundError` /
`InactiveTenantError` unless `allow_inactive: true`), and yield inside
`runtime.with_tenant(tenant, source: :job)`. When neither `"tenant_id"` nor `"tenant_bypass"` is
present, it SHALL raise `TenantMissingError` if `require_tenant: true`, else yield unscoped.

#### Scenario: Transactional job synchronizes RLS on the already-open transaction
- **WHEN** a `mankai-jobs-sql` `transactional: true` job runs inside `finish_within_transaction`
  with `metadata["tenant_id"] == acme.id`
- **THEN** `runtime.with_tenant` notifies the configured SQL enforcer so `set_config` applies on
  the already-open transaction before the job body executes and resets in `ensure`

#### Scenario: Non-system job missing tenant metadata fails closed on perform
- **WHEN** `require_tenant: true` and `"jobs.export_report"` runs with empty `metadata`
- **THEN** `Mankai::Tenancy::TenantMissingError` is raised without executing the job body
