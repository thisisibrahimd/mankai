# Spec Delta

## Purpose

Defines the operations an app's admin screens or console use to invite, import, disable, enable
and reset accounts, and to end their sessions.

## ADDED Requirements

### Requirement: Admin operations take no principal
The `auth.admin.*` operations SHALL act on an `account_id` or email given by the caller and SHALL
NOT check permissions. Authorization is the app's responsibility, and the docs SHALL say so.

#### Scenario: Calling from a console
- **WHEN** a console script calls `auth.admin.disable.call(account_id:)`
- **THEN** the account is disabled

### Requirement: Creating or inviting an account
`auth.admin.create_account.call(email:, invite: false)` SHALL create an account without a
password and return `Success(Account)`, or `Failure(:email_taken)` for an existing email. With
`invite: true` it SHALL also send an `:invitation` delivery.

#### Scenario: Inviting a colleague
- **WHEN** an admin invites `bob@example.com`
- **THEN** an account without a password exists, and an `:invitation` delivery is sent

### Requirement: Recovery-dependent operations
Invitations, `force_reset` deliveries and `issue_recovery_token` complete through
`auth.reset_password`. When `:recovery` is off, they SHALL raise `ConfigurationError` saying to
enable `:recovery`.

#### Scenario: Inviting without recovery
- **WHEN** `create_account` is called with `invite: true` and `:recovery` is off
- **THEN** it raises `ConfigurationError`, and no account is created

### Requirement: Disabling
`auth.admin.disable.call(account_id:)` SHALL set `disabled_at`, revoke all the account's sessions
with reason `:disabled`, and emit `mankai.auth.account_disabled`.

#### Scenario: Disabling a signed-in user
- **WHEN** an account with two sessions is disabled
- **THEN** both sessions are revoked, and the account can't sign in

### Requirement: Enabling
`auth.admin.enable.call(account_id:)` SHALL clear `disabled_at` and emit
`mankai.auth.account_enabled`.

#### Scenario: Re-enabling
- **WHEN** a disabled account is enabled
- **THEN** it can sign in with its password again

### Requirement: Unlocking
`auth.admin.unlock.call(account_id:)` SHALL clear `locked_until` and `failed_attempts` and emit
`mankai.auth.unlocked`, whatever the `unlock_strategy`.

#### Scenario: Support unlocks an account
- **WHEN** an admin unlocks an account locked with `unlock_strategy: :email`
- **THEN** the owner can sign in with their password at once

### Requirement: Revoking sessions
`auth.admin.revoke_sessions.call(account_id:)` SHALL revoke every active session of the account
with reason `:admin` and return `Success(count)`.

#### Scenario: Suspected compromise
- **WHEN** an admin revokes the sessions of an account with 3 active sessions
- **THEN** it returns `Success(3)`, and all devices are signed out

### Requirement: Forcing a password reset
`auth.admin.force_reset.call(account_id:)` SHALL delete the password hash, revoke all sessions with
reason `:admin`, and send a `:reset_password` delivery.

#### Scenario: Forced reset
- **WHEN** an admin forces a reset
- **THEN** the old password no longer works, and the user receives a reset delivery

### Requirement: Issuing a recovery token
`auth.admin.issue_recovery_token.call(account_id:)` SHALL return `Success(token)`: a
`:reset_password` token, or an `:invitation` token when the account has no password. It SHALL
send no delivery. The token SHALL NOT appear in events or logs.

#### Scenario: Support desk recovery
- **WHEN** support issues a recovery token for a user who lost access to their email
- **THEN** the call returns a token that `auth.reset_password` accepts, and no email is sent

### Requirement: Importing accounts
`auth.admin.import_account.call(email:, password_hash: nil, confirmed_at: nil, created_at: nil)`
SHALL create an account with the given hash. It SHALL return `Failure(:email_taken)` for an
existing email, and `Failure(:unsupported_hash)` unless the main or a legacy hasher recognizes the
hash within its bounds.

#### Scenario: Importing a Devise user
- **WHEN** an account is imported with a bcrypt hash, with `legacy_hashers: [:bcrypt]` and Devise's pepper as `legacy_pepper`
- **THEN** it is created, and the user can sign in with their old password

#### Scenario: Unknown hash format
- **WHEN** the hash is `$md5$...`
- **THEN** it returns `Failure(:unsupported_hash)`, and nothing is created

### Requirement: Unknown accounts
Every admin operation that takes an `account_id` SHALL return `Failure(:not_found)` for an unknown
one.

#### Scenario: A typo in the id
- **WHEN** `auth.admin.enable` is called with an unknown id
- **THEN** it returns `Failure(:not_found)`
