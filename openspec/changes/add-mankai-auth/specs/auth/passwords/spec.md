# Spec Delta

## Purpose

Defines how passwords are hashed, verified, upgraded and validated, so stored passwords resist
offline attack and password rules follow NIST SP 800-63B.

## ADDED Requirements

### Requirement: Hasher selection
`hasher` SHALL accept `:argon2id` (the default), `:bcrypt`, or an object responding to `hash`,
`verify` and `needs_rehash?`. When the gem a built-in or legacy hasher needs can't be loaded
(matched with an exact `LoadError#path` guard so transitive dependency failures aren't masked),
`prepare` SHALL raise `ConfigurationError` naming the Gemfile line to add.

#### Scenario: Missing argon2 gem
- **WHEN** `hasher` is `:argon2id` and the `argon2` gem isn't bundled
- **THEN** `prepare` raises `ConfigurationError` saying to add `gem "argon2"`

### Requirement: Hasher input
The main hasher SHALL hash and verify the NFKC-normalized password. When `pepper` is set, it SHALL
use `HMAC-SHA256(pepper, normalized_password)` instead. Legacy hashers SHALL verify the raw input
as submitted.

#### Scenario: Equivalent Unicode forms
- **WHEN** a password set with a precomposed `é` is entered with `e` plus a combining accent
- **THEN** it verifies

### Requirement: Argon2id parameters
The `:argon2id` hasher SHALL default to memory 19 MiB, 2 iterations and parallelism 1, and SHALL
accept overrides through `hasher_options`. Hashes SHALL be stored as PHC strings.

#### Scenario: Default hash format
- **WHEN** a password is hashed with defaults
- **THEN** the stored hash starts with `$argon2id$v=19$m=19456,t=2,p=1$`

### Requirement: Never store plain passwords
Passwords SHALL NOT be stored, logged, put in events, or kept in any value object after hashing.

#### Scenario: Inspecting a failure
- **WHEN** sign-up fails validation
- **THEN** the returned errors and emitted events contain no password

### Requirement: Bounded hash parameters
Before verifying a stored hash, the hasher SHALL parse its parameters and SHALL refuse hashes that
exceed the bounds: Argon2 memory 1 GiB, iterations 10 and parallelism 16; bcrypt cost 16. A
refused hash SHALL fail verification and emit `mankai.auth.hash_out_of_bounds`.

#### Scenario: A hostile imported hash
- **WHEN** a stored hash declares Argon2 memory of 4 GiB
- **THEN** verification fails without allocating it, and `mankai.auth.hash_out_of_bounds` is emitted

### Requirement: Rehash on sign-in
After a successful password check, if `needs_rehash?` is true or a legacy hasher matched, the
password SHALL be rehashed with the main hasher and stored in the same request.

#### Scenario: Upgrading a Devise hash
- **WHEN** a user with a bcrypt hash signs in correctly, with `legacy_hashers: [:bcrypt]`
- **THEN** the stored hash becomes an Argon2id hash

#### Scenario: Raising the cost
- **WHEN** `hasher_options` raise the iterations and a user signs in
- **THEN** their hash is replaced with one using the new iterations

### Requirement: Legacy pepper
When `legacy_pepper` is set, legacy hashers SHALL verify `password + legacy_pepper`, which is
Devise's scheme. After a successful legacy verification, the rehash SHALL use the main hasher's
input rules, including `pepper` if set.

#### Scenario: Devise peppered hash
- **WHEN** a bcrypt hash created by Devise with pepper `p` is verified with `legacy_hashers: [:bcrypt]` and `legacy_pepper: "p"`
- **THEN** the correct password verifies, and the stored hash becomes an Argon2id hash

### Requirement: Password policy
A new password SHALL be 15 to 128 characters long by default, counted after NFKC normalization.
It SHALL NOT equal the account's email, and SHALL have no composition rules. Failures SHALL return
`Failure([:invalid_input, {password: [...]}])`.

#### Scenario: Too short
- **WHEN** sign-up receives a 14-character password with defaults
- **THEN** it returns `Failure([:invalid_input, {password: ["is too short"]}])`

#### Scenario: No composition rules
- **WHEN** the password is 20 lowercase letters
- **THEN** it is accepted

### Requirement: Similarity to the email
A new password SHALL be rejected when, compared case-insensitively, it contains the email's local
part (if 4 or more characters) or is within Levenshtein distance 3 of the email or its local part.

#### Scenario: Password built from the email
- **WHEN** `ada.lovelace@example.com` chooses `Ada.Lovelace2026!!`
- **THEN** it returns `Failure([:invalid_input, {password: ["is too similar to your email"]}])`

### Requirement: Explicit breach check choice
`breach_check` SHALL be required. It SHALL be `:hibp`, a container key (resolving to an object
implementing `#call(password)` returning `true` when breached and `false` otherwise), or `:none`.
With `:none`, the provider SHALL log one structured warning at start. Every new password SHALL
pass the check after the other policy checks.

#### Scenario: Breach check unset
- **WHEN** the provider is prepared without `breach_check`
- **THEN** `prepare` raises `ConfigurationError` explaining `:hibp`, a key, or `:none`

### Requirement: Built-in Have I Been Pwned check
`:hibp` SHALL query the range API using only the first 5 hex characters of the SHA-1 hash, with
padding requested. It SHALL reject a password seen more than `max_breaches` (default 0) times. It
SHALL time out after `breach_check_timeout` (2 s), cap response bodies at 1 MiB (including bounded
`Zlib::Inflate` if compressed), and perform the HTTP request outside the LRU cache mutex.

#### Scenario: Only a prefix is sent
- **WHEN** the HIBP check runs for a new password
- **THEN** the outgoing request contains a 5-character hash prefix and never the password or its full hash

#### Scenario: Oversized HIBP response
- **WHEN** the HIBP endpoint returns a body larger than 1 MiB
- **THEN** `:hibp` aborts reading and treats it as a breach-check error (failing open with `mankai.auth.breach_check_error`, or failing closed when `breach_check_fail_closed` is true)

### Requirement: Breach check network errors
On a timeout or network error, `:hibp` SHALL accept the password, log a structured warning and
emit `mankai.auth.breach_check_error`, unless `breach_check_fail_closed` is true.

#### Scenario: HIBP unreachable
- **WHEN** the HIBP API is unreachable during sign-up with defaults
- **THEN** sign-up proceeds, and `mankai.auth.breach_check_error` is emitted

### Requirement: Caching breach results
`:hibp` SHALL cache each range response by its 5-character prefix for `breach_check_cache_ttl`
(default 1 h), expiring in-process entries via `Process.clock_gettime(Process::CLOCK_MONOTONIC)`
(injectable for sleep-free unit tests). The cache SHALL be in-process, bounded to 10,000 prefixes
and guarded by a mutex, unless `breach_check_cache_key` names a cache component.

#### Scenario: Two checks with the same prefix
- **WHEN** two new passwords whose SHA-1 hashes share a prefix are checked within an hour
- **THEN** only one request is sent to the range API

### Requirement: Breached-password rejection
A password that the check reports as breached SHALL be rejected with
`Failure([:invalid_input, {password: ["has appeared in a data breach"]}])`.

#### Scenario: A breached password
- **WHEN** the breach check returns true for a new password
- **THEN** the password change returns the breach error, and nothing is stored

### Requirement: bcrypt length limit
The `:bcrypt` hasher SHALL reject passwords longer than 72 bytes with an `:invalid_input` failure,
instead of truncating them.

#### Scenario: Long password with bcrypt
- **WHEN** `hasher` is `:bcrypt` and a 100-byte password is set
- **THEN** it returns `Failure([:invalid_input, {password: [...]}])`

### Requirement: Changing a password
`auth.change_password.call(principal:, password:)` SHALL do the following:

- require a recent sign-in and apply the policy;
- store the new hash;
- revoke every other session of the account with reason `:password_changed`, keeping the current
  one;
- send a `:password_changed` delivery when a notifier is configured.

#### Scenario: Other devices signed out
- **WHEN** a user with three sessions changes their password from one of them
- **THEN** only the current session is still active, and a `:password_changed` delivery is sent
