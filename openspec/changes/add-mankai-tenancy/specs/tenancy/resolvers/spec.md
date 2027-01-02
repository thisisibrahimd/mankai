# Spec Delta

## Purpose

Defines composable, fail-closed Rack request resolvers that map incoming HTTP requests to `Tenant`
values while guarding against host spoofing, malformed inputs, and conflicting tenant identifiers.

## ADDED Requirements

### Requirement: Resolver Result contract
Every resolver SHALL be a stateless, thread-safe callable (`#call(request)`) receiving a
`Rack::Request` and returning `Dry::Monads::Result`: `Success(Tenant)` or one of
`Failure(:missing)`, `Failure(:not_found)`, `Failure(:suspended)`, `Failure(:deleted)`,
`Failure(:invalid)`, or `Failure(:ambiguous)`.

#### Scenario: Suspended and deleted tenants return distinct failures
- **WHEN** a resolver finds a tenant whose `status` is `:suspended` or `:deleted`
- **THEN** it returns `Failure(:suspended)` or `Failure(:deleted)` rather than `Success(tenant)`

### Requirement: Safe host extraction
`Resolvers::HostExtractor` SHALL read `request.env["HTTP_HOST"]` directly when
`trust_forwarded_host: false` (default), never relying on `Rack::Request#host`'s implicit
`X-Forwarded-Host` fallback. When `trust_forwarded_host: true`, it SHALL take the leftmost entry of
`HTTP_X_FORWARDED_HOST` before falling back to `HTTP_HOST`. Whitespace, userinfo (`@`), commas in
`HTTP_HOST`, control chars, or invalid ports SHALL return `Failure(:invalid)`.

#### Scenario: Host spoofing, IPv6, and absent Host handling
- **WHEN** `trust_forwarded_host: false` and `HTTP_X_FORWARDED_HOST` is `"evil.example.com"` while
  `HTTP_HOST` is `"acme.app.example.com:443"`
- **THEN** `HostExtractor` extracts `"acme.app.example.com"`
- **AND** `[::1]:3000` or an absent `HTTP_HOST` returns `Failure(:missing)` for domain resolvers,
  while `"acme.example.com, evil.com"` in `HTTP_HOST` returns `Failure(:invalid)`

### Requirement: Subdomain resolver with explicit base domain allowlist
`Resolvers::Subdomain` SHALL require a non-empty `base_domains:` allowlist of valid multi-label
domains (refusing wildcards or single-label TLDs with `ConfigurationError`), extract a single valid
DNS label before the matched base domain, return `Failure(:missing)` for non-matching hosts, apex
domains, and `reserved_subdomains:`, and resolve via `store.find_by_slug`.

#### Scenario: Matching, apex, reserved, and multi-level hosts
- **WHEN** `base_domains: ["app.example.com"]` and `reserved_subdomains: %w[www api]`
- **THEN** `acme.app.example.com` returns `Success(acme)`, `app.example.com` / `www.app.example.com` /
  `portal.acme.io` return `Failure(:missing)`, and `a.b.app.example.com` returns `Failure(:invalid)`

### Requirement: CustomDomain resolver with ignore_domains subdomain matching
`Resolvers::CustomDomain` SHALL normalize the extracted host (lowercase, port and trailing dot
stripped), return `Failure(:missing)` if the host equals or is a subdomain (`*.domain`) of any
entry in `ignore_domains:`, validate DNS hostname syntax, and resolve via
`store.find_by_domain(host, verified_only: true)`.

#### Scenario: Verified custom domain resolves while app base subdomains are ignored
- **WHEN** `ignore_domains: ["app.example.com"]` and `portal.acme.io` is verified for `acme`
- **THEN** `portal.acme.io` returns `Success(acme)`, unverified `draft.acme.io` returns
  `Failure(:not_found)`, and `acme.app.example.com` returns `Failure(:missing)`

### Requirement: Header and Path resolvers
`Resolvers::Header` (`header:`, `lookup: :id | :slug`) SHALL reject malformed values with
`Failure(:invalid)` and blank/absent values with `Failure(:missing)`. `Resolvers::Path` (`prefix:`,
`lookup: :slug | :id`, `strip: false`) SHALL enforce exact segment boundaries and reject
URL-encoded slashes or dot-segments (`%2f`, `..`).

#### Scenario: Path boundary, traversal, and trailing-slash strip
- **WHEN** `Resolvers::Path.new(store:, prefix: "/t", strip: true)` processes `/tenant/acme`,
  `/t/acme%2F..`, and `/t/acme`
- **THEN** `/tenant/acme` returns `Failure(:missing)`, `/t/acme%2F..` returns `Failure(:invalid)`,
  and `/t/acme` resolves `acme` with `SCRIPT_NAME` appended by `/t/acme` and `PATH_INFO` set to `"/"`

### Requirement: Session resolver
`Resolvers::Session` (`key: :tenant_id`, `lookup: :id | :slug`) SHALL read
`request.env["rack.session"]` safely without raising when session middleware is absent, return
`Failure(:missing)` for absent or blank values, and reject non-String values (such as `false`) as
`Failure(:invalid)`.

#### Scenario: Session absent or non-String value
- **WHEN** `request.env["rack.session"]` is absent, or `session[:tenant_id]` is `false`
- **THEN** an absent session returns `Failure(:missing)` without raising, and `false` returns
  `Failure(:invalid)`

### Requirement: Composite resolver with strict ambiguity detection
`Resolvers::Composite` SHALL evaluate an ordered array of resolvers with configurable `strategy:`
(`:strict` default, or `:first_match`). Under `:strict`, it SHALL evaluate all resolvers and return
`Failure(:ambiguous)` if two resolvers identify different tenants or if one resolves a tenant while
another returns `:not_found`, `:suspended`, `:deleted`, or `:invalid`.

#### Scenario: Subdomain and CustomDomain compose cleanly under strict strategy
- **WHEN** `Composite([Subdomain(base_domains: ["app.example.com"]), CustomDomain(ignore_domains: ["app.example.com"])])`
  receives `acme.app.example.com` and `portal.acme.io`
- **THEN** `acme.app.example.com` returns `Success(acme)` (because `CustomDomain` returns `:missing`)
  and `portal.acme.io` returns `Success(acme)` (because `Subdomain` returns `:missing`)

#### Scenario: Conflicting subdomain and header rejected under strict strategy
- **WHEN** `Subdomain` resolves tenant `acme` and `Header` resolves tenant `globex`
- **THEN** `Composite` (default `:strict`) returns `Failure(:ambiguous)`
