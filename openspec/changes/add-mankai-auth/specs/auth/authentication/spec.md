# Spec Delta

## Purpose

Defines how an email and password are checked and turned into a principal, without revealing
whether an account exists, and how HTTP Basic credentials are checked.

## ADDED Requirements

### Requirement: Checking credentials
`auth.authenticate.call(email:, password:, client:)` SHALL return `Success(Principal)` with
`methods` `[AuthMethod(method: :password, completed_at: now)]` and `assurance_level` 1 when
the password matches. It SHALL NOT create a
session.

#### Scenario: Correct password
- **WHEN** a confirmed, unlocked account signs in with its password
- **THEN** it returns `Success(Principal)` with that account's id, and no session row is created

### Requirement: Failure reasons
`authenticate` SHALL return `Failure(:invalid_credentials)` for an unknown email, a wrong password
or an account without a password. It SHALL return `Failure(:locked)`, `Failure(:disabled)` or
`Failure(:unconfirmed)` as specified below.

#### Scenario: Unknown email
- **WHEN** the email has no account
- **THEN** it returns `Failure(:invalid_credentials)`

#### Scenario: Wrong password
- **WHEN** the password is wrong
- **THEN** it returns `Failure(:invalid_credentials)`

### Requirement: Equal timing
For an unknown email, an account without a password, or a locked or disabled account,
`authenticate` SHALL verify the password against a dummy hash made with the main hasher, so the
response takes as long as a real check.

#### Scenario: Unknown email timing
- **WHEN** 50 sign-ins with unknown emails and 50 with known emails and wrong passwords are timed
- **THEN** both groups each performed one full hash verification

### Requirement: Locked and disabled accounts
For a locked or disabled account, `authenticate` SHALL return `Failure(:locked)` or
`Failure(:disabled)` without checking the real password, and SHALL NOT count the attempt.

#### Scenario: Correct password while locked
- **WHEN** a locked account signs in with its correct password
- **THEN** it returns `Failure(:locked)`, and `failed_attempts` is unchanged

### Requirement: Unconfirmed accounts
With `:confirmation` on, an unconfirmed account whose `allow_unconfirmed_for` grace period has
passed SHALL get `Failure(:unconfirmed)`, but only after its password matched.

#### Scenario: Within the grace period
- **WHEN** `allow_unconfirmed_for` is 3 days and an account created yesterday signs in correctly
- **THEN** it returns `Success(Principal)`

#### Scenario: After the grace period
- **WHEN** the same account signs in correctly 4 days after creation
- **THEN** it returns `Failure(:unconfirmed)`

### Requirement: Sign-in rate limits
After input validation, `authenticate` SHALL check `sign_in_ip` and then `sign_in_email`, keyed on
the normalized email, before loading the account. When
either is exceeded, it SHALL return `Failure([:rate_limited, retry_after])` without checking the
password.

#### Scenario: Credential stuffing from one IP
- **WHEN** one IP makes 31 sign-in attempts in 5 minutes with defaults
- **THEN** the 31st returns `Failure([:rate_limited, retry_after])`

### Requirement: Successful sign-in effects
A successful check SHALL reset `failed_attempts` to 0 and clear an expired `locked_until`, and
SHALL emit `mankai.auth.authenticated`.

#### Scenario: Counter reset
- **WHEN** an account with 4 failed attempts signs in correctly
- **THEN** its `failed_attempts` is 0

### Requirement: Input validation
`authenticate` SHALL validate and normalize `email`, and check that `password` is a String within
its maximum length (checking `hash.key?` in `dry-schema` rules), before any other work. It SHALL
return `Failure([:invalid_input, errors])` otherwise.

#### Scenario: Oversized password
- **WHEN** the password is 10,000 characters
- **THEN** it returns `Failure([:invalid_input, ...])` without hashing

### Requirement: HTTP Basic
With `:http_basic` on, `auth.http_basic.call(request)` SHALL decode the `Authorization: Basic`
header (rejecting headers larger than 4 KiB, non-Basic schemes, invalid Base64, invalid UTF-8,
missing `:` separator, or NUL/control characters with `Failure(:invalid_credentials)` without
raising; splitting on the first `:` so passwords may contain colons) and check it with the same
rules as `authenticate`, including lockout, but with its own buckets. On success it SHALL return a
`Principal` with `session_id` nil and create no session.

#### Scenario: Valid basic credentials
- **WHEN** a request carries a correct Basic header (including a password containing `:`)
- **THEN** `auth.http_basic` returns `Success(Principal)` with `session_id` nil

#### Scenario: Malformed or oversized Basic header
- **WHEN** a request carries an invalid Base64 Basic header, a 16 KiB header, or decoded credentials with no `:`
- **THEN** `auth.http_basic` returns `Failure(:invalid_credentials)` without raising or hashing

### Requirement: HTTP Basic counts only failures
`auth.http_basic` SHALL check `http_basic_failure_ip` and `http_basic_failure_email` with
`cost: 0` before verifying, and SHALL count against them only when verification fails. It SHALL NOT
use the `sign_in_*` buckets.

#### Scenario: A busy API client
- **WHEN** an API client makes 1,000 correctly authenticated requests in 5 minutes
- **THEN** none is rate limited

#### Scenario: Guessing over Basic
- **WHEN** one IP sends 31 Basic requests with wrong passwords within 5 minutes, with defaults
- **THEN** the 31st returns `Failure([:rate_limited, retry_after])` without verifying

#### Scenario: Missing header
- **WHEN** a request has no Authorization header
- **THEN** it returns `Failure(:missing_credentials)`
