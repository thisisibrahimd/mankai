# Spec Delta

## Purpose

Defines the stateless, signed, purpose-bound tokens used in emailed links, and how they expire and
stop working once used.

## ADDED Requirements

### Requirement: Token format
Tokens SHALL have the form `v1.<payload>.<mac>`. The payload SHALL be base64url JSON with keys
`p` (purpose), `a` (account id), `e` (expiry as Unix seconds) and `f` (fingerprint). The MAC SHALL
be base64url HMAC-SHA256 over `"v1." + payload`. Tokens SHALL be URL-safe.

#### Scenario: Issuing a token
- **WHEN** `auth.tokens.issue(:reset_password, account_id)` succeeds
- **THEN** the token has three dot-separated parts, the first being `v1`, and contains only URL-safe characters

### Requirement: Purposes
Purposes SHALL be `:reset_password`, `:invitation`, `:confirmation`, `:email_change` and
`:unlock`. `issue` and `verify` SHALL raise `ArgumentError` for any other purpose.

#### Scenario: Unknown purpose
- **WHEN** code calls `issue(:login, account_id)`
- **THEN** it raises `ArgumentError`

### Requirement: Per-purpose keys
Each purpose SHALL be signed with a key derived from the secret by HKDF-SHA256, with the purpose
in the derivation info. A token for one purpose SHALL NOT verify for another.

#### Scenario: Cross-purpose use
- **WHEN** a `:confirmation` token is verified as `:reset_password`
- **THEN** verify returns `Failure(:invalid)`

### Requirement: Key rotation
Tokens SHALL be signed with the first key in `secret_keys`, and SHALL verify against any key in
the list.

#### Scenario: Rotating secrets
- **WHEN** `secret_keys` changes from `[old]` to `[new, old]`
- **THEN** tokens issued under `old` still verify, and new tokens are signed with `new`

#### Scenario: Retiring a key
- **WHEN** `secret_keys` changes to `[new]`
- **THEN** tokens signed with `old` return `Failure(:invalid)`

### Requirement: Fingerprints make tokens single-use
Each token SHALL carry a keyed fingerprint of the account state for its purpose, as listed in
design.md. Verification SHALL return `Failure(:stale)` when the current state no longer matches.

#### Scenario: Reusing a reset link
- **WHEN** a reset token is used to set a password and then used again
- **THEN** the second use returns `Failure(:stale)`

#### Scenario: Password changed elsewhere
- **WHEN** a reset token is issued, and the user then changes their password while signed in
- **THEN** the token returns `Failure(:stale)`

#### Scenario: Email changed after a reset was sent
- **WHEN** a reset token is sent to the old address, and the account's email then changes
- **THEN** the token returns `Failure(:stale)`

#### Scenario: Returning to an earlier pending address
- **WHEN** a user requests a change to `b@x.com`, completes a change to `c@x.com`, and then requests `b@x.com` again
- **THEN** the first `b@x.com` link returns `Failure(:stale)`, because `email` differs

### Requirement: Atomic consumption
An operation that consumes a token SHALL re-check the fingerprinted state inside its transaction
and write with the store's compare-and-set methods. When the write conflicts, it SHALL return
`Failure(:stale)` and change nothing.

#### Scenario: Two confirmations at once
- **WHEN** the same confirmation link is submitted twice concurrently
- **THEN** one returns `Success`, the other `Failure(:stale)`, and one `account_confirmed` event is published

### Requirement: Fingerprints reveal nothing
The fingerprint SHALL be an HMAC with a derived key over the state. It SHALL NOT contain or reveal
the password hash or email.

#### Scenario: Decoding a token
- **WHEN** an attacker decodes a reset token's payload
- **THEN** it contains the account id, purpose, expiry and an opaque 16-byte fingerprint only

### Requirement: Expiry
Each purpose SHALL expire after its lifetime setting: `reset_password_within` 1 h,
`invitation_within` 7 d, `confirm_within` 3 d, `email_change_within` 1 d and `unlock_within` 1 d.
An expired token SHALL return `Failure(:expired)`.

#### Scenario: An old reset link
- **WHEN** a reset token is verified 61 minutes after issue with defaults
- **THEN** it returns `Failure(:expired)`

### Requirement: Verification results
`verify(purpose, token)` SHALL return `Success(account_id)`, `Failure(:invalid)`,
`Failure(:expired)` or `Failure(:stale)`. It SHALL reject tokens longer than 2,048 bytes before
Base64 or JSON decoding, SHALL compare both MACs and fingerprints in constant time using
`Rack::Utils.secure_compare`, and SHALL never raise for malformed input.

#### Scenario: Garbage input
- **WHEN** verify receives `"v1.%%%.???"`, `nil` or a 10 KB string
- **THEN** it returns `Failure(:invalid)` without decoding oversized input

#### Scenario: Deleted account
- **WHEN** a token's account was deleted
- **THEN** verify returns `Failure(:stale)`

### Requirement: Issuing loads current state
`issue(purpose, account_id)` SHALL read the account's current state to compute the fingerprint,
and SHALL return `Success(token)` or `Failure(:not_found)`.

#### Scenario: Issuing in a job
- **WHEN** a delivery job issues a confirmation token for an existing account
- **THEN** it receives `Success(token)`
