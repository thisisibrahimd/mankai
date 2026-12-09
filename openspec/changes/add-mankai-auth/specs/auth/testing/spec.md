# Spec Delta

## Purpose

Gives apps and store authors helpers to test authentication without real hashing costs, booted
servers or a database.

## ADDED Requirements

### Requirement: Loading test helpers
`require "mankai/auth/testing"` SHALL load the test helpers. Requiring `mankai/auth` alone SHALL
NOT load them.

#### Scenario: Production boot
- **WHEN** an app requires only `mankai/auth`
- **THEN** `Mankai::Auth::Testing` is not defined

### Requirement: Fast hasher
`Mankai::Auth::Testing::FastHasher` SHALL implement the hasher contract with a cheap keyed digest,
and SHALL refuse to be built unless `HANAMI_ENV` or `RACK_ENV` is `test`.

#### Scenario: Using it outside tests
- **WHEN** `FastHasher.new` is called with `RACK_ENV=staging`
- **THEN** it raises `ConfigurationError`

### Requirement: Fixed clock
`Mankai::Auth::Testing::FakeClock` SHALL return a settable time and support `advance(seconds)`, so
expiry and timeouts can be tested without sleeping. It SHALL be passed through the provider's
`clock` setting.

#### Scenario: Expiring a reset token
- **WHEN** a test issues a reset token and advances the clock 3601 seconds
- **THEN** verifying it returns `Failure(:expired)`

### Requirement: Test sign-in middleware
`Mankai::Auth::Testing::Middleware` SHALL be a Rack middleware that the app adds explicitly in the
test environment, after its session middleware. When a request carries `X-Mankai-Auth-Test-Token`,
it SHALL write that token under `session_key` in the Rack session. It SHALL refuse to be built
unless `HANAMI_ENV` or `RACK_ENV` is `test`.

#### Scenario: Refusing staging
- **WHEN** the middleware is built with `RACK_ENV=staging`
- **THEN** it raises `ConfigurationError`

### Requirement: Signing in in request specs
`Mankai::Auth::Testing.sign_in(rack_test_session, account_id:, container:)` SHALL create a real
session row and set the `X-Mankai-Auth-Test-Token` header on the rack-test session, so later
requests are signed in through the middleware.

#### Scenario: A signed-in request spec
- **WHEN** a request spec signs in and then requests a protected page
- **THEN** the page responds 200

### Requirement: Recording notifier
`Mankai::Auth::Testing::RecordingNotifier` SHALL record every `Delivery` it receives. It SHALL
provide `deliveries` and `last(kind)`.

#### Scenario: Asserting a reset email
- **WHEN** a test requests a reset with the recording notifier
- **THEN** `last(:reset_password)` returns that account's delivery

### Requirement: Shared store examples
`mankai/auth/testing/store_examples` SHALL define RSpec shared examples covering every requirement
in `auth/store-interface`. Both built-in stores SHALL pass them.

#### Scenario: A third-party store
- **WHEN** a store author includes the shared examples for their store
- **THEN** every store-interface requirement is tested against it
