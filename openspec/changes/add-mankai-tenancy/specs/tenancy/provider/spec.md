# Spec Delta

## Purpose

Defines the `dry-system` provider source for `mankai-tenancy`, its five-stage lazy boot and slice
lifecycle, boot-time configuration validation, and the `hanami tenancy` CLI commands.

## ADDED Requirements

### Requirement: Provider registration and components
`Mankai::Tenancy::ProviderSource` SHALL register via
`Dry::System.register_provider_source(:tenancy, group: :mankai_tenancy, source: ProviderSource)`.
On `start`, it SHALL register `"tenancy"` (`Runtime`), `"tenancy.jobs_middleware"`,
`"tenancy.workflows"`, and `"tenancy.sockets"`, plus `"tenancy.middleware"` (`Middleware::Factory`),
`"tenancy.store"`, `"tenancy.enforcer"`, and `"tenancy.verifier"` when configured.

#### Scenario: Booting a provider with Memory store and Subdomain resolver
- **WHEN** a `dry-system` container registers `:tenancy` with `store: :memory` and a `Subdomain`
  resolver factory
- **THEN** `container["tenancy"]` is a `Runtime` and `container["tenancy.middleware"]` is a
  `Middleware::Factory` responding to both `#new(app)` and `#call(app)`

### Requirement: Cheap, lazy, retry-safe, and fork-safe lifecycle
`ProviderSource#prepare` SHALL register all `mankai.tenancy.*` events on `notifications` up front
without caching a null instrumenter. `ProviderSource#start` SHALL spawn zero threads, execute zero
database queries, allocate zero extra database pools, and reset memoized state so retrying `start`
after a `ConfigurationError` succeeds cleanly. `ProviderSource#stop` SHALL detach only owned
enforcer/store resources and never disconnect a shared app database pool.

#### Scenario: Provider start performs zero DB queries and spawns zero threads
- **WHEN** `container.start(:tenancy)` runs with `Mankai::Tenancy::SQL.store` and
  `Mankai::Tenancy::SQL.enforcer`
- **THEN** `Thread.list.size` does not increase, zero SQL statements execute during `start`, and
  `container.stop(:tenancy)` leaves the app's `Sequel::Database` pool connected

### Requirement: Strict boot configuration validation
Invalid settings (`store`, `resolver`, `enforcer`, `verifier`, `runtime`, `id_delimiter`,
`require_tenant`, `allow_bypass`, `allow_inactive`, `exempt_paths`, `exempt_mode`, `on_failure`,
`system_jobs`, `system_workflows`, `logger_key`, `notifications_key`, `clock`) SHALL raise
`Mankai::Tenancy::ConfigurationError` with actionable fix text rather than `NoMethodError` or
unguarded `ArgumentError`.

#### Scenario: Invalid resolver raises ConfigurationError
- **WHEN** `config.resolver = 123` is configured and the provider starts
- **THEN** `Mankai::Tenancy::ConfigurationError` is raised stating what is expected and how to fix it

### Requirement: Slice isolation and shared app tenancy
`ProviderSource` SHALL support registration inside any Hanami slice sharing the app's `"tenancy"`
runtime, `"tenancy.store"`, or `"tenancy.enforcer"` without shutting down shared resources on slice
`stop` and without assuming unloaded slices (`HANAMI_SLICES`) exist. Configuring a pre-built
`config.enforcer` bound to another `Runtime` without passing that matching `config.runtime` SHALL
raise `ConfigurationError`.

#### Scenario: Stopping a slice does not detach the app's enforcer
- **WHEN** a slice configures `config.runtime = Hanami.app["tenancy"]` and
  `config.enforcer = Hanami.app["tenancy.enforcer"]` and the slice stops
- **THEN** the app's `tenancy.enforcer` remains attached and functional
- **AND** omitting `config.runtime` while sharing a pre-bound `config.enforcer` raises
  `ConfigurationError`

### Requirement: Hanami CLI install and verify commands
When `Hanami::CLI` is loaded, `mankai-tenancy` SHALL register
`hanami tenancy install [--backend=sql] [--table-prefix=tenancy_] [--migration-dsl=ROM::SQL]`
(additive-only via `CLI.installers[:sql]`, exiting `0` on success or `1` on error without editing
existing app files) and `hanami tenancy verify [--provider=tenancy]` (resolving `"#{provider}.verifier"`,
printing the report and remediation SQL, and exiting `0` if `report.ok?` or `1` on failure or
missing verifier).

#### Scenario: Install command never modifies existing app config files
- **WHEN** `hanami tenancy install` runs in a Hanami app with `mankai-tenancy-sql` loaded
- **THEN** it creates the migration file under `config/db/migrate/`, prints setup snippets, exits
  `0`, and leaves `config/app.rb`, `config/settings.rb`, and `config/routes.rb` untouched

#### Scenario: Verify command exits non-zero when RLS verification fails
- **WHEN** `hanami tenancy verify` runs against a database whose verifier reports issues (or when
  no verifier is configured)
- **THEN** it prints actionable remediation output and exits with status `1`
