# Spec Delta

## Purpose

Defines how repeated wrong passwords temporarily lock an account, how the lock ends, and how the
owner can always regain access through an unlock link or a password reset.

## ADDED Requirements

### Requirement: Counting failures
With `:lockout` on, each wrong password for an existing, unlocked account SHALL increment
`failed_attempts` atomically. This applies to sign-in, HTTP Basic and reauthentication.

#### Scenario: A wrong password
- **WHEN** an account with 2 failed attempts gets a wrong password
- **THEN** `failed_attempts` is 3

#### Scenario: A wrong Basic password
- **WHEN** an account with 2 failed attempts gets a wrong password over HTTP Basic
- **THEN** `failed_attempts` is 3

### Requirement: Owner can always recover
A password reset SHALL clear any lock, whatever the `unlock_strategy`. The docs SHALL explain that
anyone who knows an email can lock the account again after each lock ends, and SHALL list the
settings that soften this.

#### Scenario: Locked by someone else
- **WHEN** an attacker keeps an account locked with `unlock_strategy: :email`, and the owner completes a password reset
- **THEN** the lock is cleared, and the owner can sign in with the new password

### Requirement: Locking
When `failed_attempts` reaches `maximum_attempts`, the account SHALL be locked. `locked_until`
SHALL be set to now plus `unlock_in`, `failed_attempts` reset to 0, and `mankai.auth.locked`
emitted.

#### Scenario: Tenth failure
- **WHEN** an account with defaults gets its 10th consecutive wrong password
- **THEN** `locked_until` is one hour from now

### Requirement: Locking ends sessions
Locking SHALL NOT revoke sessions at once, but resolving a session of a locked account SHALL fail
with `:locked` and revoke it, as specified in `auth/sessions`.

#### Scenario: Signed-in device during a lock
- **WHEN** an account is locked while signed in on a laptop
- **THEN** the laptop's next request returns `Failure(:locked)`

### Requirement: Unlock email
With `unlock_strategy` `:email` or `:both`, locking SHALL send an `:unlock` delivery.
`auth.unlock.call(token:)` SHALL verify an `:unlock` token, clear `locked_until` and
`failed_attempts`, and return `Success(Account)`.

#### Scenario: Unlocking by link
- **WHEN** a locked user opens their unlock link
- **THEN** the account is unlocked, and later sign-ins with the correct password succeed

### Requirement: Unlocking after a time
With `unlock_strategy` `:time` or `:both`, an account whose `locked_until` has passed SHALL be
treated as unlocked.

#### Scenario: Lock expired
- **WHEN** a user signs in correctly 61 minutes after being locked with defaults
- **THEN** authentication succeeds

### Requirement: Email-only unlocking
With `unlock_strategy` `:email`, `locked_until` SHALL be stored far in the future, so only the
unlock link, a password reset or `auth.admin.unlock` can unlock the account.

#### Scenario: Waiting does not help
- **WHEN** `unlock_strategy` is `:email` and the user tries again a day later
- **THEN** authentication returns `Failure(:locked)`

### Requirement: Requesting another unlock email
`auth.request_unlock.call(email:, client:)` SHALL return `Success()` for any valid email. It SHALL
send `:unlock` only to an existing, locked account, and only when `unlock_strategy` isn't `:time`.
It SHALL check the `unlock_ip` and `unlock_email` buckets.

#### Scenario: Not locked
- **WHEN** an unlock email is requested for an unlocked account
- **THEN** it returns `Success()`, and no delivery is sent

### Requirement: Stale unlock links
Unlocking, or a new lock, SHALL change `locked_until`, so earlier unlock tokens return
`Failure(:stale)`.

#### Scenario: Old unlock link after a new lock
- **WHEN** an account is unlocked, locked again, and the first unlock link is used
- **THEN** it returns `Failure(:stale)`
