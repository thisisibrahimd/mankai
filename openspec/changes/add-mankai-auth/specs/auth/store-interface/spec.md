# Spec Delta

## Purpose

Defines the public contract between mankai-auth and its stores, so the memory store, the SQL store
and third-party stores behave the same and can be checked by shared examples.

## ADDED Requirements

### Requirement: Value results
Every store read SHALL return `Account`, `Session` or `Identity` values, or `nil` when nothing is
found. It SHALL never return a Hash or a mutable object.

#### Scenario: Finding an account
- **WHEN** `find_account(id)` finds a row
- **THEN** it returns a frozen `Mankai::Auth::Account`

#### Scenario: A missing account
- **WHEN** `find_account` is called with an unknown id
- **THEN** it returns `nil`

### Requirement: Account methods
A store SHALL implement the following account methods:

- `find_account`, `find_account_by_email`, `create_account` (returning `Success(Account)` or
  `Failure(:email_taken)`) and `update_account` (returning `Success(Account)` or
  `Failure(:conflict)`)
- `increment_failed_attempts` and `reset_failed_attempts`
- `delete_account` (returning `Success()`)

`create_account` SHALL return `Failure(:email_taken)` when the normalized email exists.

#### Scenario: Duplicate email
- **WHEN** two accounts are created with `a@example.com`
- **THEN** the second returns `Failure(:email_taken)`

### Requirement: Atomic failed-attempt counter
`increment_failed_attempts(id)` SHALL add one atomically and return the new count, so concurrent
failures are never lost.

#### Scenario: Concurrent failures
- **WHEN** 8 threads each increment the same account once
- **THEN** the counter is 8

### Requirement: Compare-and-set writes
`update_account(id, attributes, expected: {})` and `set_password_hash(account_id, hash,
expected: :any)` SHALL write only if the stored values still equal `expected`, returning
`Success(Account)` or `Success()`. Otherwise they SHALL return `Failure(:conflict)` and write
nothing. `expected: nil` SHALL mean "no hash stored".

#### Scenario: Racing token consumers
- **WHEN** two threads call `set_password_hash` for one account, both expecting the same old hash
- **THEN** one succeeds and the other returns `Failure(:conflict)`

### Requirement: Password methods
A store SHALL implement `find_password_hash(account_id)`, `set_password_hash(account_id, hash)`
(returning `Success()` or `Failure(:conflict)`) and `delete_password(account_id)` (returning
`Success()`). An account SHALL have at most one password hash.

#### Scenario: Replacing a hash
- **WHEN** `set_password_hash` is called twice for one account
- **THEN** only the second hash is stored

### Requirement: Identity methods
A store SHALL implement `find_identity(provider, subject)`, `list_identities(account_id)`,
`create_identity` (returning `Success(Identity)` or `Failure(:identity_taken)`) and
`delete_identity` (returning `Success()` or `Failure(:last_method)`). `create_identity` SHALL
return `Failure(:identity_taken)` for an existing provider and subject.

#### Scenario: A taken identity
- **WHEN** an identity is created for a provider and subject that already exist
- **THEN** it returns `Failure(:identity_taken)`

### Requirement: Last sign-in method guard
`delete_identity` SHALL return `Failure(:last_method)` when it would leave the account with no
password and no identities.

#### Scenario: Removing the only method
- **WHEN** an account without a password deletes its only identity
- **THEN** it returns `Failure(:last_method)`, and the identity remains

### Requirement: Session methods
A store SHALL implement the following session methods:

- `create_session` (returning `Success(Session)` or `Failure(:token_collision)`),
  `find_session(id)`, `find_session_by_digest(digest)` and
  `list_sessions(account_id, active_only:, limit:)`
- `touch_session(id, at)` and `update_session(id, **attributes)` (for `expires_at`,
  `authenticated_at` and `methods`)

`find_session` and `find_session_by_digest` SHALL return expired and revoked rows; callers SHALL
check them.

#### Scenario: Finding a revoked session
- **WHEN** `find_session_by_digest` is called for a revoked session's digest
- **THEN** it returns the `Session` with `revoked_at` set

### Requirement: Revoking and deleting sessions
A store SHALL implement `revoke_session(id, at:, reason:)` and
`revoke_sessions(account_id, at:, reason:, except: nil)`, which return the number revoked and leave
already-revoked rows unchanged. It SHALL also implement `delete_ended_sessions(before:, limit:)`.

#### Scenario: Revoking all but one
- **WHEN** `revoke_sessions(account_id, at: now, reason: :signed_out_everywhere, except: current_id)` runs for an account with 3 active sessions
- **THEN** it returns 2, only the current session is active, and all 3 rows still exist

#### Scenario: Batched cleanup
- **WHEN** `delete_ended_sessions(before: cutoff, limit: 100)` runs with 250 sessions that ended before the cutoff
- **THEN** it deletes 100 and returns 100, and active sessions are untouched

### Requirement: Cascading deletes
`delete_account` SHALL remove the account's password, identities and sessions in the same
transaction.

#### Scenario: Deleting an account
- **WHEN** an account with a password, one identity and two sessions is deleted
- **THEN** none of those rows remain

### Requirement: Transactions
A store SHALL implement `transaction { ... }`. Writes inside the block SHALL commit or roll back
together. A nested call SHALL join the outer transaction. `Stores::Memory#transaction` SHALL NOT
hold a global monitor across user callbacks (such as a notifier calling back into the store or
doing I/O).

#### Scenario: Rolling back
- **WHEN** a block creates an account and then raises
- **THEN** no account exists afterwards

### Requirement: Store errors
Unexpected storage or adapter failures (such as connection drops or serialization errors) SHALL
raise `Mankai::Auth::StoreError` with the original exception preserved as `cause`.

#### Scenario: Wrapping adapter failures
- **WHEN** an underlying database error occurs during a store call
- **THEN** it raises `Mankai::Auth::StoreError` whose `#cause` is the original error

### Requirement: Ids and times
Stores SHALL persist the ids they are given (`acct_`, `idn_`, `ses_` prefixed ULIDs) and SHALL
return times in UTC with at least millisecond precision.

#### Scenario: Round-tripping a time
- **WHEN** a session is created with `authenticated_at` at 12:00:00.123 UTC
- **THEN** reading it back returns 12:00:00.123 UTC
