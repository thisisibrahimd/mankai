# Spec Delta

## Purpose

Defines the events mankai-auth publishes on the app's notifications bus for monitoring and
auditing, who publishes each one, and what their payloads may contain.

## ADDED Requirements

### Requirement: Event registration
The provider SHALL register every event in design.md's event table, under `mankai.auth.`, in
`prepare` (using a thread-safe `Instrumenter#register`), so apps and other providers can subscribe
before any fires. Every registered event SHALL be documented 1:1 in `gems/mankai-auth/README.md`.

#### Scenario: Subscribing at boot
- **WHEN** an app subscribes to `mankai.auth.locked` in a provider that starts after auth is prepared
- **THEN** the subscription succeeds before any account is locked

### Requirement: Publishers and triggers
Each event SHALL be published only by the components and on the triggers listed in design.md's
event table, with exactly the payload fields listed there. Every `duration` payload field SHALL be
measured using `Process.clock_gettime(Process::CLOCK_MONOTONIC)`.

#### Scenario: Disabling publishes
- **WHEN** an admin disables an account with two active sessions
- **THEN** `mankai.auth.account_disabled` is published with the `account_id`, and `mankai.auth.session_revoked` once with `count: 2` and `reason: :disabled`

### Requirement: One event per bulk revoke
A call that revokes several sessions SHALL publish one `mankai.auth.session_revoked` with
`count`. A call that revokes one session SHALL publish it with `session_id`.

#### Scenario: Signing out everywhere
- **WHEN** a user with 4 active sessions signs out everywhere else
- **THEN** one `session_revoked` is published with `count: 3` and `reason: :signed_out_everywhere`

### Requirement: Expiry events
`auth.current` SHALL publish `mankai.auth.session_expired` with `reason: :expired` for an expired
session, including one at the age cap, and with `reason: :idle` for an idle timeout.

#### Scenario: Idle timeout
- **WHEN** a session is used after its idle timeout
- **THEN** `session_expired` is published with `reason: :idle`

### Requirement: Rate limit events
Every rate-limited result SHALL publish `mankai.auth.rate_limited` with `bucket` and
`retry_after`. Rate-limited results SHALL NOT also publish `authentication_failed`.

#### Scenario: Rate limit event
- **WHEN** a sign-in is rate limited
- **THEN** `mankai.auth.rate_limited` is published with the bucket name, and no `authentication_failed`

### Requirement: Payload allow-list
Payload fields SHALL come only from this list: `account_id`, `session_id`, `reason`, `bucket`,
`kind`, `methods`, `count`, `retry_after` and `duration`.

#### Scenario: A failed sign-in
- **WHEN** a sign-in fails with a wrong password
- **THEN** `mankai.auth.authentication_failed` carries `reason: :invalid_credentials`, the `account_id` and `duration`

### Requirement: No secrets or personal data
Event payloads and structured logs SHALL NOT contain emails, passwords, password hashes, tokens,
token digests, IP addresses or user agents.

#### Scenario: Unknown email failure
- **WHEN** a sign-in fails for an unknown email
- **THEN** the event carries `reason: :invalid_credentials`, `account_id: nil`, and no email

#### Scenario: Recovery token issued
- **WHEN** an admin issues a recovery token
- **THEN** `mankai.auth.recovery_token_issued` is published with the `account_id` and no token

### Requirement: Structured logging
Diagnostic warnings and errors (such as `:none` opt-outs, insecure session cookie warnings,
rate-limiter errors, and breach-check errors) SHALL log via `logger.tagged("mankai-auth")` using
structured keyword arguments (compatible with `Hanami::UniversalLogger` with stdlib `Logger`
fallback), and SHALL NEVER call `Kernel#warn`.

#### Scenario: Logging with a stdlib Logger
- **WHEN** `logger` is a plain Ruby `Logger` without `#tagged`
- **THEN** warnings are formatted cleanly without raising `NoMethodError` or calling `Kernel#warn`

### Requirement: Free without a bus
When no component is registered under `notifications_key`, the provider SHALL wire
`Instrumenter::NULL` so publishing does nothing and allocates no payloads.

#### Scenario: No notifications component
- **WHEN** the app has no `"notifications"` component
- **THEN** operations run without error and publish nothing
