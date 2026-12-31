# Spec Delta

## Purpose

Defines how a user who forgot their password requests a reset link and sets a new password, and
how invited users set their first password, without revealing whether an email is registered.

## ADDED Requirements

### Requirement: Requesting a reset
With `:recovery` on, `auth.request_reset.call(email:, client:)` SHALL return `Success()` for any
valid email. For an existing, enabled account it SHALL send a `:reset_password` delivery.

#### Scenario: Registered email
- **WHEN** a reset is requested for a registered email
- **THEN** it returns `Success()`, and a `:reset_password` delivery for that account is sent

#### Scenario: Unknown email
- **WHEN** a reset is requested for an unregistered email
- **THEN** it returns `Success()`, and no delivery is sent

### Requirement: Notifying unknown recipients
With `notify_unknown_recipients` true (default false), `request_reset` for an unregistered email
SHALL send a `:reset_unknown_email` delivery with `account_id` nil to that address.

#### Scenario: Someone tries to reset an unregistered address
- **WHEN** `notify_unknown_recipients` is true and a reset is requested for an unregistered email
- **THEN** the notifier receives `Delivery(kind: :reset_unknown_email, account_id: nil, email: ...)`

### Requirement: Indistinguishable responses
`request_reset` SHALL consume the same rate-limit buckets and return the same result for
registered, unregistered and disabled emails.

#### Scenario: Comparing results
- **WHEN** resets are requested for a registered and an unregistered email
- **THEN** both return `Success()`, and both count against `reset_ip` and `reset_email`

### Requirement: Reset rate limits
`request_reset` SHALL check `reset_ip` and `reset_email`. When either is exceeded, it SHALL return
`Failure([:rate_limited, retry_after])` for registered and unregistered emails alike.

#### Scenario: Flooding one inbox
- **WHEN** a sixth reset is requested for one email within an hour with defaults
- **THEN** it returns `Failure([:rate_limited, retry_after])`, and no sixth delivery is sent

### Requirement: Resetting the password
`auth.reset_password.call(token:, password:, client:, purpose: :reset_password)` SHALL accept
`purpose` `:reset_password` or `:invitation`. It SHALL verify the token for that purpose and apply
the password policy, then do the following in one transaction:

- store the new hash;
- revoke all the account's sessions with reason `:password_reset`;
- clear `failed_attempts` and `locked_until`;
- set `confirmed_at` if it's unset;
- send `:password_changed`.

It SHALL return `Success(Principal)`.

#### Scenario: Successful reset
- **WHEN** a valid reset token and policy-compliant password are submitted
- **THEN** the hash changes, every existing session is revoked, and the account is unlocked

### Requirement: Reset confirms the email
A completed reset or invitation SHALL set `confirmed_at` when it's unset, because the link reached
the account's email. The account can then sign in without a separate confirmation.

#### Scenario: Unconfirmed account resets its password
- **WHEN** an unconfirmed account past its grace period completes a password reset
- **THEN** `confirmed_at` is set, and signing in with the new password succeeds

### Requirement: Reset failures
`reset_password` SHALL return `Failure(:invalid)`, `Failure(:expired)` or `Failure(:stale)` from
the token, `Failure(:disabled)` for a disabled account, or `Failure([:invalid_input, errors])` for
a policy failure. In every failure case it SHALL change nothing.

#### Scenario: Reused link
- **WHEN** a reset token is submitted a second time
- **THEN** it returns `Failure(:stale)`, and the password is unchanged

#### Scenario: Disabled after the email was sent
- **WHEN** an account is disabled after a reset email was sent, and the link is used
- **THEN** it returns `Failure(:disabled)`

### Requirement: Concurrent submissions
When two submissions of the same token race, exactly one SHALL succeed and the other SHALL return
`Failure(:stale)`.

#### Scenario: Double submit
- **WHEN** the same reset token is submitted twice at the same moment
- **THEN** one returns `Success`, the other `Failure(:stale)`, and only one hash change is stored

### Requirement: Signing in after reset
The returned `Principal` SHALL have `authenticated_at` set to now and one `:password`
`AuthMethod` completed now. The caller SHALL decide whether to sign it in.

#### Scenario: Generated action signs in
- **WHEN** the generated reset action receives `Success(principal)`
- **THEN** it calls `auth.session.sign_in` and redirects

### Requirement: Invitations
An `:invitation` token SHALL complete through `reset_password` with `purpose: :invitation`, like a
reset, and SHALL also confirm the account.

#### Scenario: Accepting an invitation
- **WHEN** an invited user sets a password through their invitation link
- **THEN** the account has a password and is confirmed
