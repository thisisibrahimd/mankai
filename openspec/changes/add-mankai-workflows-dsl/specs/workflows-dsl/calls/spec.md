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
`content`, `response`) and `redirect`, treating statuses outside 200–299 (or 200–399 with
`redirect`) as `communication` errors.

#### Scenario: Reading the full response
- **WHEN** an HTTP call sets `output: response`
- **THEN** the task output includes the status, headers and decoded body

### Requirement: Protocol calls
The runtime SHALL support `call: openapi`, `grpc`, `asyncapi`, `a2a` and `mcp` with the arguments
and outputs the spec defines. Each protocol's client library SHALL load only when a listed
document uses it.

#### Scenario: An OpenAPI operation
- **WHEN** a document calls `operationId: getPet` from a listed OpenAPI document
- **THEN** the runtime sends the request that operation defines, and outputs the response content

### Requirement: Custom functions map to activities
A call to a function that isn't a built-in protocol SHALL be resolved through the provider's
`functions` map, to an activity container key. Unmapped functions SHALL be rejected at boot.

#### Scenario: Calling an app operation
- **WHEN** `functions` maps `chargeCard` to `activities.charge_card`
- **THEN** `call: chargeCard` with `with` arguments runs that activity with those arguments

### Requirement: Authentication policies
Calls SHALL support `basic`, `bearer`, `digest`, `oauth2` and `oidc` authentication, inline or
from `use.authentications`. Tokens SHALL be cached in process memory only, never in history.

#### Scenario: Client credentials
- **WHEN** a call uses an `oauth2` policy with the `client_credentials` grant
- **THEN** the activity obtains a token, sends it, and reuses it until it expires

### Requirement: Secrets stay out of history
`$secrets` SHALL resolve from the provider's explicit `secrets` map. It SHALL be usable only in
expressions evaluated inside calls and processes. Using it elsewhere SHALL be rejected at boot.

#### Scenario: A secret in a header
- **WHEN** an HTTP call's header uses `${ $secrets.apiKey }`
- **THEN** the request carries the key, and no recorded event contains it

#### Scenario: A secret in a set task
- **WHEN** a `set` task uses `$secrets`
- **THEN** boot raises a configuration error explaining that this would store the secret in
  history

#### Scenario: A missing secret
- **WHEN** a call references a secret the map doesn't contain
- **THEN** the task raises an error of type `authorization` (status 403)
