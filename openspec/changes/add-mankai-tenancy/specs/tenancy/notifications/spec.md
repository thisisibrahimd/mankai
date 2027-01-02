# Spec Delta

## Purpose

Defines the `mankai.tenancy.*` `dry-monitor` notification events and structured logging contract,
ensuring zero-cost operation when unused and keeping secrets and raw headers out of payloads.

## ADDED Requirements

### Requirement: Pre-registered tenancy notification events
`Mankai::Tenancy::Instrumenter` SHALL define
`EVENTS = %w[resolve scope.enter bypass rls.set rls.violation verify].freeze` and register every
`mankai.tenancy.<event>` up front (in `ProviderSource#prepare` and `Instrumenter#initialize`) using
thread-safe registration. When no bus is present, `Instrumenter::NULL` SHALL skip payload
construction with zero overhead.

#### Scenario: Subscriber attaches before first request and receives exact payloads
- **WHEN** subscribers attach after `Hanami.prepare` and requests, scopes, RLS calls, and
  verification run
- **THEN** `resolve` emits `{duration_ms:, source:, outcome:, tenant_id:}`, `scope.enter` emits
  `{tenant_id:, source:}`, `bypass` emits `{reason:, source:}`, `rls.set` emits
  `{setting:, active:, bypassed:}`, `rls.violation` emits `{error_class:, sqlstate:, table:, tenant_id:}`
  (from `SequelExtension#execute` before re-raising PG `42501`), and `verify` emits
  `{ok:, database_type:, checked_tables:, issues_count:}`

#### Scenario: Event list matches documentation 1:1
- **WHEN** `Mankai::Tenancy::Instrumenter::EVENTS` is audited against `gems/mankai-tenancy/README.md`
- **THEN** every registered `mankai.tenancy.*` event is documented and no undocumented events exist

### Requirement: Structured secret-safe logging and payloads
Notification payloads and `Mankai::Tenancy::Logging` structured log entries SHALL include only
non-secret operational metadata (`tenant_id`, `source`, `outcome`, `reason`, `setting`, `table`,
`duration_ms`) and SHALL NEVER include raw HTTP headers, cookies, session tokens, query strings, or
arbitrary tenant metadata values. Logging SHALL use `logger.tagged("mankai-tenancy")` when
supported and fall back cleanly to stdlib `Logger`.

#### Scenario: Rejected header request logs without leaking header contents
- **WHEN** a request fails resolution with a malformed header value containing sensitive characters
- **THEN** the `mankai.tenancy.resolve` payload contains `outcome: :invalid` and `source: :http`
  and omits the raw header value
