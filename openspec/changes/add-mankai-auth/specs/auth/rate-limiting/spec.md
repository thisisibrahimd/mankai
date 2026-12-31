# Spec Delta

## Purpose

Defines the rate-limiter contract, the built-in limiters, and which requests are limited, so
credential stuffing and email flooding are throttled by default.

## ADDED Requirements

### Requirement: Explicit choice
`rate_limiter` SHALL be a limiter object, a factory called at start with a context holding the
container, or `:none`. `:none` SHALL log one warning at start saying that authentication isn't
rate limited.

#### Scenario: Opting out
- **WHEN** `rate_limiter` is `:none`
- **THEN** the provider starts and logs one warning, and no operation is rate limited

### Requirement: Limiter contract
A limiter SHALL respond to `call(bucket, key, limit:, period:, cost: 1)`. It SHALL return
`Success(remaining)` when allowed, or `Failure([:rate_limited, retry_after])` with `retry_after`
in whole seconds. With `cost: 0` it SHALL only check, without counting.

#### Scenario: Within the limit
- **WHEN** a bucket with limit 5 receives its 3rd counted call in the period
- **THEN** the limiter returns `Success(2)`

#### Scenario: Checking without counting
- **WHEN** a bucket with limit 5 and 2 counted calls is checked with `cost: 0` three times
- **THEN** each check returns `Success(3)`

### Requirement: Hashed keys
Operations SHALL pass limiter keys as hex SHA-256 digests of the bucket's subject (the IP, the
normalized email or the account ID), never the raw value.

#### Scenario: Inspecting the limiter store
- **WHEN** sign-ins for `ada@example.com` are limited
- **THEN** the limiter store contains no `ada@example.com` string

### Requirement: Memory limiter
`Mankai::Auth::RateLimiters::Memory.new(monotonic_clock: ...)` SHALL count per process under a
mutex, measure window expiry via `Process.clock_gettime(Process::CLOCK_MONOTONIC)` (injectable for
sleep-free unit tests), drop expired windows, and reset safely after `Process.fork`.

#### Scenario: Thread safety
- **WHEN** 10 threads each make one counted call to a limit-5 bucket at the same time
- **THEN** exactly 5 calls succeed

### Requirement: Cache limiter
`RateLimiters::Cache.factory(cache_key:)` SHALL return a factory that the provider calls at start.
The factory SHALL resolve the cache component from the container at first use, and count with its
`increment` in fixed windows. `RateLimiters::Cache.new(cache:)` SHALL do the same without a
container.

#### Scenario: Shared across processes
- **WHEN** two processes share a SQL cache store and each makes 6 sign-ins for one email with limit 10
- **THEN** the 11th and 12th attempts return `Failure([:rate_limited, ...])`

### Requirement: Buckets and defaults
Operations SHALL check the buckets with the default limits and counting rules in design.md.
`rate_limits` SHALL override any bucket's `limit` and `period`.

#### Scenario: Overriding a bucket
- **WHEN** `rate_limits` is `{sign_in_email: {limit: 5, period: 600}}`
- **THEN** the 6th sign-in for one email within 10 minutes is rate limited

### Requirement: Rate limits on requests that send email
Each operation that emails an address supplied by the caller SHALL check these buckets: sign-up
(`sign_up_ip`, `sign_up_email`), reset (`reset_ip`, `reset_email`), resend-confirmation
(`confirmation_ip`, `confirmation_email`), request-unlock (`unlock_ip`, `unlock_email`) and
change-email (`change_email_account`, for a signed-in account).

#### Scenario: Flooding an inbox through sign-up
- **WHEN** one email is used for 6 sign-ups within an hour, with confirmation on
- **THEN** the 6th returns `Failure([:rate_limited, ...])`, and at most 5 `:already_registered` deliveries are sent

### Requirement: Limiter errors
If the limiter raises, the operation SHALL log a structured error and emit
`mankai.auth.rate_limiter_error`. It SHALL treat the request as allowed, or return
`Failure([:rate_limited, nil])` when `rate_limiter_fail_closed` is true.

#### Scenario: Cache store unavailable
- **WHEN** the cache raises during a sign-in with defaults
- **THEN** the sign-in proceeds, and a `mankai.auth.rate_limiter_error` event is emitted

#### Scenario: Failing closed
- **WHEN** the cache raises during a sign-in with `rate_limiter_fail_closed: true`
- **THEN** it returns `Failure([:rate_limited, nil])`
