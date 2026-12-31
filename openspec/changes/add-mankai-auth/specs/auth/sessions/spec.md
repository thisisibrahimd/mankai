# Spec Delta

## Purpose

Defines server-side sessions: how a principal is signed in through the Rack session, resolved on
each request, timed out, reauthenticated and revoked.

## ADDED Requirements

### Requirement: Signing in
`auth.session.sign_in(request, response, principal, client:, remember: false)` SHALL do the following:

- create an `ses_` session row with the SHA-256 digest of a new 32-byte random token;
- store only the raw token under `session_key` in the Rack session;
- ask Rack to renew the session id;
- return `Success(Session)`.

#### Scenario: A new session
- **WHEN** a principal is signed in
- **THEN** a session row exists, its `token_digest` is the SHA-256 of the token in the Rack session, and the raw token is not stored in the database

### Requirement: Replacing the browser's previous session
Signing in SHALL revoke the session referenced by the token already present under
`session_key`, if any, with reason `:replaced`.

#### Scenario: Signing in twice in one browser
- **WHEN** a browser signs in as user A and then as user B
- **THEN** user A's session from that browser is revoked with reason `:replaced`, and its row is kept

### Requirement: Rotating session keys on sign-in
Signing in SHALL delete the Rack session keys listed in `clear_session_keys` (default
`["_csrf_token"]`), so the framework issues a new CSRF token for the signed-in session. Other app
keys SHALL be kept.

#### Scenario: New CSRF token after sign-in
- **WHEN** a Hanami app with CSRF protection signs a user in
- **THEN** the next form is rendered with a different CSRF token from the one before sign-in

### Requirement: Session metadata
A session row SHALL record `authenticated_at`, `last_seen_at` and `created_at` as the sign-in time.
It SHALL also record `expires_at` (sign-in time plus `session_lifetime`, or `remember_for` when
remembered), the principal's `methods` and `assurance_level`, the client IP, and the user agent
truncated to 255 characters. `created_at` SHALL never change.

#### Scenario: Expiry of a normal session
- **WHEN** a principal signs in at 09:00 with `session_lifetime` 24 h
- **THEN** the row's `expires_at` is 09:00 the next day

### Requirement: Resolving the current principal
`auth.current.call(request, response = nil)` SHALL return `Success(Principal)` for an active
session: one with no `revoked_at` and an `expires_at` in the future. It SHALL return
`Failure(:unauthenticated)` when there is no token or no matching row, and `Failure(:expired)`
when the row has expired. Actions, `before` callbacks, and middleware SHALL pass `response` so
remember-cookie refresh and invalid-cookie deletion write to the response under Rack 3; read-only
callers such as views MAY omit `response` and read from the per-request cache without mutating
cookies.

#### Scenario: No session
- **WHEN** a request has no token under `session_key` and no remember cookie
- **THEN** it returns `Failure(:unauthenticated)`

#### Scenario: Revoked elsewhere
- **WHEN** the session was revoked by sign-out-everywhere on another device
- **THEN** the next request returns `Failure(:unauthenticated)`, and the token is removed from the Rack session

### Requirement: Per-request caching
`auth.current` SHALL look up the store at most once per request and session key, and SHALL return
the same result to later calls in that request. `sign_in` SHALL replace the cached result and
`sign_out` SHALL clear it.

#### Scenario: Calling twice
- **WHEN** an action calls `auth.current.call(request, response)` and its view calls `auth.current.call(request)` in one request
- **THEN** the store is queried once

#### Scenario: Signing in mid-request
- **WHEN** an action signs a user in and its view then calls `auth.current.call(request)`
- **THEN** the view gets `Success(Principal)` for the new session

### Requirement: Account checks on resolve
`auth.current` SHALL return `Failure(:disabled)` for a disabled account and `Failure(:locked)` for a
locked one, and SHALL revoke that session with reason `:disabled` or `:locked`.

#### Scenario: Locked during a session
- **WHEN** an account becomes locked while it has an active session
- **THEN** that session's next request returns `Failure(:locked)`

### Requirement: Throttled activity updates
`auth.current` SHALL update `last_seen_at` only when at least `touch_interval` has passed since the
stored value.

#### Scenario: Many requests in a minute
- **WHEN** a session makes 20 requests within 30 seconds with a 60-second `touch_interval`
- **THEN** `last_seen_at` is written at most once

### Requirement: Extending sessions
With `extend_sessions` true, `auth.current.call(request, response)` SHALL extend a session when
`now - (expires_at - lifetime) >= extend_after`. Lifetime is `remember_for` for remembered
sessions and `session_lifetime` otherwise. `expires_at` SHALL become now plus lifetime, and when
`response` is provided the remember cookie's expiry SHALL be refreshed on `response`.

#### Scenario: A daily user stays signed in
- **WHEN** `extend_sessions` is true and a remembered user returns every day
- **THEN** their session keeps moving 30 days ahead, written at most once a day, and the remember cookie expiry is refreshed on `response`

### Requirement: Absolute session age
No extension SHALL move `expires_at` beyond `created_at` plus `max_session_age` (default 90 d).
At that age the user SHALL sign in again.

#### Scenario: Reaching the cap
- **WHEN** an extended session reaches 90 days after `created_at`
- **THEN** `auth.current` returns `Failure(:expired)`

### Requirement: Idle timeout
With `:timeout` on, a session whose `last_seen_at` is older than `idle_timeout` SHALL resolve to
`Failure(:expired)`, and the session SHALL be revoked with reason `:idle`. Remembered sessions
SHALL follow `remember_idle_timeout` instead, which applies whether or not `:timeout` is on, as
specified in `auth/remember-me`.

#### Scenario: Idle too long
- **WHEN** `idle_timeout` is 30 minutes and a session is used again after 31 minutes
- **THEN** `auth.current` returns `Failure(:expired)`

### Requirement: Recent sign-in check
`Principal#recently_authenticated?(now, window)` SHALL be true when `now - authenticated_at` is at
most the window. Operations that need it SHALL return `Failure(:reauthentication_required)`
otherwise.

#### Scenario: Within the window
- **WHEN** `authenticated_at` was 5 minutes ago and the window is 10 minutes
- **THEN** a password change proceeds

### Requirement: Authentication methods
Each session SHALL store its methods as an ordered list of `AuthMethod` values (`method`,
`completed_at`, `assurance_level`). `Principal#methods` SHALL return that list. Reauthentication
SHALL append an entry rather than replace the list.

#### Scenario: Reauthenticating adds an entry
- **WHEN** a session signed in with a password at 09:00 reauthenticates at 11:00
- **THEN** its methods list has two `:password` entries, completed at 09:00 and 11:00

### Requirement: Reauthentication
`auth.session.reauthenticate(request, principal, password:, client:)` SHALL check the password
under the `reauthenticate_account` limit. On success it SHALL set `authenticated_at` to now,
append an `AuthMethod`, and return `Success(Principal)`. A wrong password SHALL return
`Failure(:invalid_credentials)`, and an exceeded limit SHALL return
`Failure([:rate_limited, retry_after])`.

#### Scenario: Re-entering the password
- **WHEN** a user whose sign-in is 2 hours old reauthenticates with the correct password
- **THEN** it returns `Success(Principal)` with `authenticated_at` set to now, and a password change succeeds

### Requirement: Reauthentication failures and lockout
With `:lockout` on, a wrong password during reauthentication SHALL count as a failed attempt. A
locked or disabled account SHALL get `Failure(:locked)` or `Failure(:disabled)` without checking
the password.

#### Scenario: Guessing from a stolen session
- **WHEN** a session holder enters 10 wrong passwords at reauthentication with defaults
- **THEN** the account is locked, and the session's next request returns `Failure(:locked)`

### Requirement: Signing out
`auth.session.sign_out(request, response)` SHALL revoke the current session with reason
`:signed_out`, remove the token from the Rack session, clear the remember cookie when `:remember`
is on, and return `Success()`.

#### Scenario: Sign out
- **WHEN** a signed-in user signs out
- **THEN** it returns `Success()`, the session's `revoked_at` is set, the row is kept, and the next request is unauthenticated

### Requirement: Clearing browser data on sign-out
With `clear_site_data` true (the default), sign-out over HTTPS SHALL set the response header
`Clear-Site-Data: "cookies", "storage", "cache"`. Over plain HTTP it SHALL NOT set it, because
browsers ignore it there.

#### Scenario: HTTPS sign-out
- **WHEN** a user signs out over HTTPS with defaults
- **THEN** the response carries `Clear-Site-Data: "cookies", "storage", "cache"`

#### Scenario: Opting out
- **WHEN** `clear_site_data` is false
- **THEN** sign-out sets no `Clear-Site-Data` header

### Requirement: Listing and revoking sessions
`auth.session.list(principal)` SHALL return the account's active sessions, newest first.
`revoke(principal, session_id)` SHALL load the session by id, revoke it with reason `:revoked`, and
return `Success()`. A missing session, or one of another account, SHALL return
`Failure(:not_found)`. Revoking SHALL NOT require a recent sign-in.

#### Scenario: Revoking a lost phone
- **WHEN** a recently signed-in user revokes their phone's session
- **THEN** it returns `Success()`, and the phone's next request is unauthenticated

#### Scenario: Another account's session
- **WHEN** a user tries to revoke a session id that belongs to someone else
- **THEN** it returns `Failure(:not_found)`

### Requirement: Signing out everywhere
`auth.session.sign_out_everywhere(principal, keep_current: true)` SHALL revoke every active
session of the account with reason `:signed_out_everywhere`, except the current one when
`keep_current` is true, and return `Success(count)`. It SHALL NOT require a recent sign-in.

#### Scenario: Keeping the current device
- **WHEN** a user with 4 sessions signs out everywhere else
- **THEN** it returns `Success(3)`, and only the current session is still active

### Requirement: Revoked sessions are kept
Ending a session (sign-out, revoke, expiry detected on use, disable, lock, password change or
reset) SHALL set `revoked_at` and `revoke_reason` and keep the row. Only `delete_account` and
`auth.cleanup` SHALL delete session rows.

#### Scenario: History after sign-out
- **WHEN** a user signs out
- **THEN** their session row still exists, with `revoked_at` set and `revoke_reason` `signed_out`

### Requirement: Revoke reasons
`revoke_reason` SHALL be one of `signed_out`, `replaced`, `revoked`, `signed_out_everywhere`,
`password_changed`, `password_reset`, `disabled`, `locked`, `admin`, `expired` and `idle`. Values
SHALL be Symbols in Ruby and Strings in storage.

#### Scenario: Password reset reason
- **WHEN** a password reset revokes a user's sessions
- **THEN** each has `revoke_reason` `password_reset`

### Requirement: Session history
`auth.session.history(principal, limit: 50)` SHALL return the account's sessions, active and ended,
newest first, with their `revoked_at`, `revoke_reason`, IP and user agent.

#### Scenario: Recent activity page
- **WHEN** a user with 2 active and 3 revoked sessions opens their activity page
- **THEN** `history` returns all 5, newest first

### Requirement: Opt-in retention cleanup
`auth.cleanup.call(older_than:, limit: 1000)` SHALL delete up to `limit` sessions that ended (were
revoked or expired) more than `older_than` seconds ago, and return the count. `older_than` SHALL
be required, and cleanup SHALL never run on its own.

#### Scenario: A retention job
- **WHEN** an app runs `auth.cleanup.call(older_than: 90 * 86_400)` daily
- **THEN** sessions that ended more than 90 days ago are deleted in batches, and newer history is kept

#### Scenario: No implicit retention
- **WHEN** an app never calls `auth.cleanup`
- **THEN** no session row is ever deleted except through `delete_account`

### Requirement: Insecure session cookie warning
The first time a `Session` instance handles an HTTPS request whose Rack session options lack
`secure: true`, it SHALL log one structured warning per `Session` instance (tracked via an
instance mutex, never class or module mutable state) explaining how to configure the session
cookie. It SHALL change nothing.

#### Scenario: Missing secure flag
- **WHEN** an HTTPS request is signed in twice on the same `Session` instance and the Rack session options have no `secure`
- **THEN** one structured warning is logged through the configured logger (and a separate `Session` instance in another slice logs independently)

### Requirement: Missing session middleware
When a request has no Rack session, `auth.session` and `auth.current` SHALL raise
`ConfigurationError` with a Rack-agnostic message explaining how to enable Rack session middleware
(and noting Hanami's `config.actions.sessions` as an example).

#### Scenario: Sessions disabled
- **WHEN** `auth.current` is called on a request without Rack session middleware
- **THEN** it raises `ConfigurationError` explaining how to enable Rack session middleware (including `config.actions.sessions`)
