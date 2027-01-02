# Spec Delta

## Purpose

Defines the Rack 3 middleware and factory that resolve the tenant for each HTTP request, manage
`env[RACK_ENV_KEY]` safely for hijacked/streaming endpoints, and return fail-closed HTTP responses.

## ADDED Requirements

### Requirement: Rack 3 Middleware and Factory mounting contracts
`Mankai::Tenancy::Middleware` SHALL accept direct Rack kwargs (`runtime:`, `resolver:`,
`require_tenant: true`, `exempt_paths: []`, `exempt_mode: :none`, `on_failure: nil`) and lazy
Hanami container wiring (`container:, key: "tenancy.middleware"`). `Middleware::Factory` (registered
as `"tenancy.middleware"`) SHALL respond to both `#new(app)` and `#call(app)` (for Hanami 3
`Stack#use` and `Rack::Builder#use`).

#### Scenario: Lazy mounting in config/app.rb and route-scoped Hanami::Routes use
- **WHEN** `config.middleware.use Mankai::Tenancy::Middleware, container: -> { Hanami.app }` is
  declared in `config/app.rb`, or `use Hanami.app["tenancy.middleware"]` is declared in routes
- **THEN** `config/app.rb` does not boot `:tenancy` eagerly, and Hanami 3 accepts
  `Middleware::Factory` without raising `Hanami::UnsupportedMiddlewareSpecError`

### Requirement: Request scoping and RACK_ENV_KEY hygiene
On `Success(tenant)`, `Middleware#call(env)` SHALL set `env[RACK_ENV_KEY]` (`"mankai.tenant"`) to
`tenant`, leave it populated after returning (so Rack full-hijack endpoints like `mankai-sockets`
can read it on executor threads), and execute `@app.call(env)` inside `runtime.with_tenant(tenant, source: :http)`.
On exempt paths and `require_tenant: false` `:missing` requests, it SHALL delete `env[RACK_ENV_KEY]`.

#### Scenario: Request executes within tenant scope and preserves env for hijack
- **WHEN** a request resolves `acme` and the downstream app completes or raises an exception
- **THEN** inside `@app`, `runtime.current == acme` and `env["mankai.tenant"] == acme`
- **AND** after unwind, `runtime.current` is `nil` while `env["mankai.tenant"]` remains `acme` on
  `Success`

#### Scenario: Spoofed env["mankai.tenant"] is stripped on exempt or missing paths
- **WHEN** a request arrives at an exempt path with pre-populated `env["mankai.tenant"]`
- **THEN** `Middleware` deletes `env["mankai.tenant"]` before calling `@app`

### Requirement: Unconditional path rewrite restoration
`Middleware#call(env)` SHALL snapshot `SCRIPT_NAME` and `PATH_INFO` before invoking the resolver
and restore both in `ensure` regardless of whether resolution succeeds, fails, or raises.

#### Scenario: Path strip restored even on resolver or app failure
- **WHEN** `Resolvers::Path` with `strip: true` rewrites `SCRIPT_NAME` and `PATH_INFO` and a
  subsequent resolver or `@app` fails
- **THEN** original `SCRIPT_NAME` and `PATH_INFO` are restored in `ensure`

### Requirement: Exempt paths allowlist
`Middleware` SHALL accept `exempt_paths:` containing exact path Strings or Regexps (validated at
boot). Matching requests SHALL skip tenant resolution and execute without a tenant (`Context::NONE`
when `exempt_mode: :none`, or `without_tenant(reason: "exempt_path")` when `exempt_mode: :bypass`).

#### Scenario: Health check bypasses tenant resolution
- **WHEN** `exempt_paths: ["/healthz", /\A\/assets\//]` and `GET /healthz` arrives without a host
  subdomain or tenant header
- **THEN** the downstream app runs with status `200` and no tenant resolution error

### Requirement: Fail-closed error handling and on_failure contract
`require_tenant` SHALL default to `true`. On resolution failure, `Middleware` SHALL invoke
`on_failure.call(reason, request)` or its default Rack 3 responder (`content-type: "text/plain; charset=utf-8"`
with generic bodies: `:missing` -> `400`, `:not_found`/`:deleted` -> `404`, `:suspended` -> `403`,
`:invalid`/`:ambiguous` -> `400`). Under `require_tenant: false`, only `:missing` proceeds unscoped.

#### Scenario: Optional-tenant mode still blocks spoofed or suspended tenants
- **WHEN** `require_tenant: false` and the resolver returns `Failure(:ambiguous)` or
  `Failure(:suspended)`
- **THEN** `Middleware` rejects the request with `400` or `403` rather than running `@app` unscoped
