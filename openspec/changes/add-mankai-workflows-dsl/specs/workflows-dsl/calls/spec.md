# Spec Delta

## Purpose

Runs the DSL's `call` tasks as durable activities: protocol calls, custom functions mapped to app
activities, authentication policies, and secrets kept out of history.

## ADDED Requirements

### Requirement: Calls run as activities
Every `call` SHALL run as a core activity, with the task's timeout, its retry policy (from `try`
and `catch`), and its queue from `metadata.mankai.queue`.

#### Scenario: Routing a call to a queue
- **WHEN** a call task has `metadata: {mankai: {queue: gpu}}`
- **THEN** its activity job is enqueued on `gpu`

### Requirement: HTTP calls
`call: http` SHALL support `method`, `endpoint`, `headers`, `body`, `query`, `output` (`raw`,
`content`, `response`), and `redirect`, treating statuses outside 200–299 (or 200–399 with
`redirect`) as `communication` errors.

#### Scenario: Reading the full response
- **WHEN** an HTTP call sets `output: response`
- **THEN** the task output includes the status, headers and decoded body

### Requirement: Outbound HTTP security defaults
Outbound HTTP calls SHALL default to TLS certificate verification, connect/read timeouts, SSRF
blocking (loopback, RFC1918, link-local, metadata IPs; `https://` only unless opted in), a
5-redirect cap stripping `Authorization`/`Cookie` cross-origin, a max response byte cap, and
bounded `Zlib::Inflate`.

#### Scenario: SSRF and cross-origin redirect protection
- **WHEN** an HTTP call targets `http://169.254.169.254/...` or redirects to another origin while
  carrying an `Authorization` header
- **THEN** the private/metadata request is blocked by default, and cross-origin redirects strip
  `Authorization` and `Cookie` headers

### Requirement: Protocol calls
The runtime SHALL support `call: openapi`, `grpc`, `asyncapi`, `a2a` and `mcp` with the arguments
and outputs the spec defines, applying the same outbound security defaults. Each optional protocol
client library (`grpc`, Kafka, AMQP, MQTT) SHALL load lazily only when a listed document uses it,
using an exact `LoadError#path` guard and raising an actionable `ConfigurationError` naming the
exact gem to add if missing.

#### Scenario: An OpenAPI operation
- **WHEN** a document calls `operationId: getPet` from a listed OpenAPI document
- **THEN** the runtime sends the request that operation defines, and outputs the response content

### Requirement: Custom functions map to activities
A call to a function that isn't a built-in protocol SHALL be resolved through the provider's
`functions` map, to an activity container key (resolved fresh per run for `Hanami.app.reload`).
Unmapped functions SHALL be rejected at boot.

#### Scenario: Calling an app operation
- **WHEN** `functions` maps `chargeCard` to `activities.charge_card`
- **THEN** `call: chargeCard` with `with` arguments runs that activity with those arguments

### Requirement: Authentication policies
Calls SHALL support `basic`, `bearer`, `digest`, `oauth2`, and `oidc` authentication (inline or
from `use.authentications`). Credential values in YAML SHALL reference `$secrets`; literal
plaintext passwords, tokens, or client secrets in documents SHALL be rejected at boot so they are
never snapshotted into `workflow_events`.

#### Scenario: Rejecting inline plaintext credentials
- **WHEN** a document defines an inline bearer token literal instead of `$secrets`
- **THEN** boot raises `Mankai::Workflows::DSL::ConfigurationError`

### Requirement: OAuth2/OIDC token cache
OAuth2/OIDC tokens SHALL be cached in an injected process-memory cache (mutex-guarded without
holding the lock across HTTP fetches, bounded in size, expired via `Process::CLOCK_MONOTONIC`,
cleared on `stop`, and reset after `fork`), never in workflow history.

#### Scenario: Client credentials
- **WHEN** a call uses an `oauth2` policy with the `client_credentials` grant
- **THEN** the activity obtains a token, sends it, and reuses it until it expires

### Requirement: Secrets resolution & request-only scope
`$secrets` SHALL resolve from an injected plain-Ruby map/resolver (wired to `Hanami::Settings` by
the provider). It SHALL be allowed only in request-side expressions inside calls and processes
(`with`, `endpoint`, `headers`, auth, process env/args) and SHALL be rejected statically at boot
elsewhere, including `set`, `output.as`, and `export.as` (in strict and loose modes).

#### Scenario: A secret in a set, output.as, or export.as expression
- **WHEN** a `set` task, `output.as`, or `export.as` expression uses `$secrets`
- **THEN** boot raises `Mankai::Workflows::DSL::ConfigurationError` explaining that this would
  store the secret in history

#### Scenario: A missing secret
- **WHEN** a call references a secret not in the map
- **THEN** boot raises `ConfigurationError` by default (or, when `allow_missing_secrets_at_boot:
  true` is set for CTK conformance, the task raises an error of type `authorization`, status 403)

### Requirement: Secret scrubbing
Known secret values and `Authorization` headers SHALL be scrubbed from recorded error details,
history events, and structured logs.

#### Scenario: A secret in a header
- **WHEN** an HTTP call's header uses `${ $secrets.apiKey }`
- **THEN** the request carries the key, and no recorded event or log contains it
