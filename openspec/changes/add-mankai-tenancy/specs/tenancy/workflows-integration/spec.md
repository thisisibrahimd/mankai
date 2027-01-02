# Spec Delta

## Purpose

Defines the zero-hard-dependency `mankai-workflows` interceptors that propagate tenant identity
from workflow start through deterministic replay tasks, child workflows, and activity attempts.

## ADDED Requirements

### Requirement: Client interceptor stamps tenant or bypass metadata
`Integrations::Workflows#client_interceptor` SHALL handle `:start`, `:signal_with_start`, and
`:retry` (passing other ops through). Matching `system_workflows:` (even while a tenant is active)
or `runtime.bypassed?` (`allow_bypass: true`) SHALL stamp `"tenant_bypass" => true`;
`runtime.active?` SHALL stamp `"tenant_id"`. Conflicts SHALL return `Failure(:tenant_conflict)` and
unset context under `require_tenant: true` SHALL return `Failure(:tenant_missing)`.

#### Scenario: Starting or signal_with_start inside a tenant scope
- **WHEN** `workflows.start("onboarding", ...)` or `workflows.signal_with_start("onboarding", ...)`
  runs inside `runtime.with_tenant(acme)`
- **THEN** the client interceptor yields `ctx.with(metadata: ctx.metadata.merge("tenant_id" => acme.id))`

#### Scenario: System workflow stamps tenant_bypass even when started from a tenant request
- **WHEN** `"billing_sweep"` is in `system_workflows:` and `workflows.start("billing_sweep")` runs
  inside `with_tenant(acme)` or `without_tenant`
- **THEN** `ctx.metadata` receives `"tenant_bypass" => true` (and no `"tenant_id"`)

#### Scenario: Starting without a tenant fails closed
- **WHEN** `require_tenant: true`, no tenant is active, and `"onboarding"` is not in
  `system_workflows:`
- **THEN** `:start`, `:signal_with_start`, and `:retry` return `Failure(:tenant_missing)`

### Requirement: CallGuard-safe workflow task interceptor
`Integrations::Workflows#workflow_interceptor` SHALL reject conflicting `"tenant_id"` and
`"tenant_bypass" => true` with `TenantSwitchError`. It SHALL bind `"tenant_id"` via
`with_tenant(..., skip_enforcer: true)` and `"tenant_bypass" => true` via
`without_tenant(..., skip_enforcer: true)` (zero SQL/store calls under `CallGuard`), allowing
absent metadata only for `system_workflows:` or `require_tenant: false`.

#### Scenario: Replaying a workflow task under CallGuard
- **WHEN** a workflow task replays with `ctx.metadata["tenant_id"] == acme.id` and `guard_calls: true`
- **THEN** `runtime.current_id` returns `acme.id` inside the workflow without triggering
  `IllegalCallError` or issuing any SQL query

### Requirement: Activity interceptor restores tenant or bypass scope
`Integrations::Workflows#activity_interceptor` SHALL reject conflicting `"tenant_id"` and
`"tenant_bypass" => true` with `TenantSwitchError`. It SHALL resolve `"tenant_id"` via `store.find`
(checking active status unless `allow_inactive: true`) into `with_tenant`, run `"tenant_bypass"`
inside `without_tenant` (`BypassDisabledError` if disabled), and raise `TenantMissingError` when
absent under `require_tenant: true`.

#### Scenario: Regular activity of a system workflow succeeds when ctx.workflow_type is nil
- **WHEN** a `"billing_sweep"` system workflow schedules a regular activity (where `mankai-workflows`
  `ActivityRunner` passes `ctx.workflow_type == nil` and `ctx.metadata["tenant_bypass"] == true`)
- **THEN** `activity_interceptor` executes the activity inside `runtime.without_tenant` under
  `require_tenant: true` without raising `TenantMissingError`

#### Scenario: Local activity inside replay sets and clears RLS cleanly
- **WHEN** a workflow running under `workflow_interceptor` (`skip_enforcer: true`) invokes
  `local_activity` inside the open task transaction
- **THEN** `activity_interceptor` applies `set_config` for `acme.id` during the local activity and
  resets it to `""` in `ensure` before returning to workflow replay

#### Scenario: Child workflow inherits parent tenant metadata
- **WHEN** a parent workflow started under tenant `acme` starts a child workflow via `start_child`
- **THEN** `mankai-workflows`' native metadata propagation carries `"tenant_id" => acme.id` to the
  child's workflow tasks and activities automatically
