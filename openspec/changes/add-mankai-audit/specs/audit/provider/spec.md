# Spec Delta

## Purpose

Lets a Hanami 3 app (or any dry-system container) register the recorder, store and context scope as injectable components through a provider source, with every setting written out in the app's provider file.

## ADDED Requirements

### Requirement: Provider source registration
Requiring `mankai/audit` SHALL register a dry-system provider source named `:audit` in group `:mankai_audit`, and do nothing else at require time.

#### Scenario: Registering in an app
- **WHEN** an app's `config/providers/audit.rb` calls `Hanami.app.register_provider(:audit, namespace: true, from: :mankai_audit, source: :audit)` with a store configured
- **THEN** the app boots and `Hanami.app["audit.recorder"]` is a `Mankai::Audit::Recorder`

### Requirement: Registered components
With `namespace: true`, the provider SHALL register `<name>.recorder` (the `Recorder`), `<name>.store` (the store) and `<name>.context` (the `ContextScope` the recorder uses), where `<name>` is the provider's name.

#### Scenario: Injecting the recorder
- **WHEN** an operation includes `Deps["audit.recorder"]`
- **THEN** it receives the same `Recorder` instance as `Hanami.app["audit.recorder"]`

### Requirement: Store setting is required
The `store` setting SHALL have no default. It SHALL accept `:memory`, a store object (one that responds to `append`), or a factory that responds to `call(container)` such as `Mankai::Audit::SQL.store`. Starting the provider without a store, or with any other value, SHALL raise `ConfigurationError`.

#### Scenario: Store not configured
- **WHEN** the provider starts without `config.store`
- **THEN** `Mankai::Audit::ConfigurationError` is raised with a message starting `store is required`

#### Scenario: Memory store in tests
- **WHEN** the provider is configured with `config.store = :memory`
- **THEN** `audit.store` is a `Mankai::Audit::Stores::Memory`

### Requirement: Other settings
The provider SHALL have settings `redact_keys` (default `DEFAULT_REDACT_KEYS`), `max_payload_bytes` (65536), `retention_period` (nil), `notifications_key` (`"notifications"`, validated as String, Symbol, or nil, else `ConfigurationError`) and `clock` (`-> { Time.now }`), passed to the recorder unchanged. The bus SHALL be used only when the container has `notifications_key`.

#### Scenario: Retention configured
- **WHEN** the provider sets `config.retention_period = 7 * 365 * 86_400`
- **THEN** `Hanami.app["audit.recorder"].retention_period` equals 220752000

#### Scenario: Invalid notifications_key
- **WHEN** the provider sets `config.notifications_key = 123`
- **THEN** `Mankai::Audit::ConfigurationError` is raised

### Requirement: Lifecycle prepare, retry-safe start, and stop
`prepare` SHALL register `mankai.audit.{record,verify,purge}` on the notifications bus when already present in the container (without caching `NULL` if registered later). `start` SHALL spawn no threads or extra pools and SHALL close an owned store on failure so retries stay clean. `stop` SHALL close only owned stores (responding to `close`) and reset internal state in `ensure`.

#### Scenario: Start without a working store
- **WHEN** `config.store` is a factory returning a store whose `append` raises `Sequel::DatabaseConnectionError`
- **THEN** start succeeds, and the first `record` raises `StoreError`

#### Scenario: Retry after failed start
- **WHEN** `start` fails after building an owned store with `close`
- **THEN** the owned store is closed before the error propagates, and a subsequent `start` succeeds cleanly

### Requirement: Slices
A slice SHALL be able to register its own `:audit` provider in `slices/<name>/config/providers/audit.rb`, with its own store and context, independent of the app's.

#### Scenario: Slice provider
- **WHEN** slice `admin` registers the provider with `config.store = :memory`
- **THEN** `Admin::Slice["audit.recorder"]` and `Hanami.app["audit.recorder"]` are different recorders

