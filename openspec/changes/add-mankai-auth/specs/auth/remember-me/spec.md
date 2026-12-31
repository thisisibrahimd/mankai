# Spec Delta

## Purpose

Defines the remember-me cookie, which restores a long-lived session after the browser's Rack
session cookie is gone.

## ADDED Requirements

### Requirement: Remembering a session
With `:remember` on, `auth.session.sign_in(request, response, principal, client:, remember: true)`
SHALL create the session row with `remember: true` and `expires_at` set to now plus
`remember_for`. It SHALL set a cookie named `remember_cookie` on the response, holding the raw
session token.

#### Scenario: Remember box ticked
- **WHEN** a user signs in with remember on and `remember_for` 30 days
- **THEN** a remember cookie is set that expires in 30 days, and the session row expires in 30 days

### Requirement: Remember without the feature
Calling `sign_in` with `remember: true` when `:remember` is off SHALL raise `ConfigurationError`.

#### Scenario: Feature disabled
- **WHEN** an action passes `remember: true` and `features` omits `:remember`
- **THEN** `sign_in` raises `ConfigurationError` saying to enable `:remember`

### Requirement: Cookie attributes
The remember cookie SHALL be `HttpOnly` and `SameSite=Lax`, with path `remember_cookie_path`
(default `/`) and domain `remember_cookie_domain` (default none, which means host-only). It SHALL
be `Secure` when the request is HTTPS, or always when `cookie_secure` is true.

#### Scenario: HTTPS request
- **WHEN** the remember cookie is set on an HTTPS request
- **THEN** its attributes include `Secure`, `HttpOnly` and `SameSite=Lax`

#### Scenario: Shared across subdomains
- **WHEN** `remember_cookie_domain` is `example.com`
- **THEN** the cookie's `Domain` attribute is `example.com`

### Requirement: Restoring a session
When the Rack session has no token, `auth.current.call(request, response = nil)` SHALL read the
remember cookie via `auth.remember.restore(request, response)`. If its token matches a session that
is remembered, not revoked and not expired, it SHALL renew the Rack session ID, put the token in
the Rack session, and resolve it like any session.

#### Scenario: Browser restarted
- **WHEN** a remembered user returns after the session cookie was discarded
- **THEN** `auth.current.call(request, response)` returns `Success(Principal)`, the Rack session ID is new, and the Rack session holds the token

### Requirement: Invalid remember cookie
A remember cookie whose token has no remembered, active session SHALL be deleted from `response`
when `response` is provided, and resolution SHALL return `Failure(:unauthenticated)`.

#### Scenario: Revoked remembered session
- **WHEN** a remembered session was revoked and the browser sends its cookie to `auth.current.call(request, response)`
- **THEN** the cookie is cleared on `response`, and the request is unauthenticated

### Requirement: Remembered sessions and idle timeout
Remembered sessions SHALL NOT be subject to `idle_timeout`. When `remember_idle_timeout` is set,
a remembered session unused for longer SHALL expire with reason `:idle`.

#### Scenario: Returning after a week
- **WHEN** `:timeout` is on with a 30-minute `idle_timeout`, and a remembered user returns after 7 days
- **THEN** their session is restored

#### Scenario: Limiting remembered sessions
- **WHEN** `remember_idle_timeout` is 14 days and a remembered user returns after 15 days
- **THEN** `auth.current` returns `Failure(:expired)`, and the session is revoked with reason `:idle`

### Requirement: Restored sessions keep their authentication time
Restoring from the remember cookie SHALL NOT change `authenticated_at`, so restored sessions never
count as a recent sign-in.

#### Scenario: Restored then changing password
- **WHEN** a session restored from a 3-day-old remember cookie tries to change the password
- **THEN** it returns `Failure(:reauthentication_required)`

### Requirement: Forgetting
`auth.remember.forget(response)` SHALL clear the cookie. Signing out SHALL call it.

#### Scenario: Sign out clears the cookie
- **WHEN** a remembered user signs out
- **THEN** the response deletes the remember cookie
