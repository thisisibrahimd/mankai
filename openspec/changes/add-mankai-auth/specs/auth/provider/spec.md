# Spec Delta

## Purpose

Registers mankai-auth's components in a Hanami app or any dry-system container from one explicit
provider configuration, and refuses to boot when a security-relevant setting is missing.

## ADDED Requirements

### Requirement: Provider source registration
Requiring `mankai/auth` SHALL register the provider source `:auth` in the group `:mankai_auth`,
and SHALL do nothing else at require time.

#### Scenario: Registering the provider
- **WHEN** an app calls `register_provider(:auth, namespace: true, from: :mankai_auth)`
- **THEN** components are registered under keys that start with `auth.`

### Requirement: Validation and event registration in prepare
The provider's `prepare` step SHALL validate every setting (required keys, types, numeric bounds,
allowed enums, `table_prefix` syntax), require the configured hasher gem(s) with an exact
`LoadError#path` guard, and register every `mankai.auth.*` event up front on the notifications bus
when present. Every configuration error SHALL raise `Mankai::Auth::ConfigurationError` in
`prepare`, before any component is registered. The `start` step SHALL only build and register
objects.

#### Scenario: Missing hasher gem fails early
- **WHEN** `Hanami.app.prepare(:auth)` runs without the configured hasher gem bundled
- **THEN** it raises `ConfigurationError` naming the Gemfile line to add, and no component is registered

#### Scenario: Invalid numeric bound fails in prepare
- **WHEN** `password_min_length` is negative or greater than `password_max_length`, or `session_lifetime`, `maximum_attempts`, or `touch_interval` is non-positive
- **THEN** `prepare` raises `ConfigurationError` naming the setting

### Requirement: Required settings
`prepare` SHALL raise `ConfigurationError` when any of `store`, `secret_keys`, `features`,
`rate_limiter` or `breach_check` is unset. The message SHALL name the setting and show how to set
it, including the explicit `:none` opt-out where one exists.

#### Scenario: No secret
- **WHEN** the provider is prepared without `secret_keys`
- **THEN** it raises `ConfigurationError` with a message naming `config.secret_keys`

#### Scenario: No rate limiter
- **WHEN** the provider is prepared without `rate_limiter`
- **THEN** it raises `ConfigurationError` explaining that `:none` must be written to opt out

### Requirement: Secret keys
`secret_keys` SHALL accept a String or a non-empty Array of Strings, each at least 32 bytes. The
first key SHALL sign; every key SHALL verify.

#### Scenario: A short key
- **WHEN** `secret_keys` contains a 16-byte String
- **THEN** `prepare` raises `ConfigurationError`

#### Scenario: A single String
- **WHEN** `secret_keys` is one 64-byte String
- **THEN** it is used as a one-key ring

### Requirement: Feature list
`features` SHALL be an Array of symbols drawn from `:registration`, `:recovery`, `:confirmation`,
`:lockout`, `:remember`, `:timeout` and `:http_basic`. Any other symbol SHALL raise
`ConfigurationError`. Password sign-in SHALL always be on.

#### Scenario: An unknown feature
- **WHEN** `features` includes `:trackable`
- **THEN** `prepare` raises `ConfigurationError` listing the valid features

#### Scenario: An empty list
- **WHEN** `features` is `[]`
- **THEN** the provider starts with password sign-in, sessions and admin operations only

### Requirement: Notifier requirement
When `features` includes `:recovery` or `:confirmation`, or `:lockout` with an `unlock_strategy`
other than `:time`, `notifier` SHALL be set to a container key. The provider SHALL NOT resolve the
key during prepare or start.

#### Scenario: Recovery without a notifier
- **WHEN** `features` includes `:recovery` and `notifier` is unset
- **THEN** `prepare` raises `ConfigurationError`

#### Scenario: A notifier registered later
- **WHEN** `notifier` names a key that is registered after the auth provider starts
- **THEN** the provider starts, and the notifier is resolved on first delivery

### Requirement: Wiring and hashing settings
The provider SHALL accept the following settings, with defaults:

- wiring: `notifier` (nil), `sign_up_guard` (nil), `logger_key` (`"logger"`),
  `notifications_key` (`"notifications"`), `clock` (UTC now);
- hashing: `hasher` (`:argon2id`), `hasher_options` (`{}`), `legacy_hashers` (`[]`),
  `pepper` (nil), `legacy_pepper` (nil).

#### Scenario: Injecting a clock
- **WHEN** `clock` is a `Testing::FakeClock`
- **THEN** every operation, token and session uses that clock's time

### Requirement: Policy and limiter settings
The provider SHALL accept the following settings, with defaults:

- passwords: `password_min_length` (15), `password_max_length` (128);
- breach check: `max_breaches` (0), `breach_check_timeout` (2 s), `breach_check_fail_closed`
  (false), `breach_check_cache_ttl` (1 h), `breach_check_cache_key` (nil);
- rate limiting: `rate_limits` (`{}`), `rate_limiter_fail_closed` (false).

#### Scenario: Unknown bucket override
- **WHEN** `rate_limits` names a bucket that doesn't exist
- **THEN** `prepare` raises `ConfigurationError` listing the buckets

### Requirement: Session and cookie settings
The provider SHALL accept the following settings, with defaults:

- `session_key` (`"mankai.auth"`), `session_lifetime` (24 h), `idle_timeout` (30 min),
  `reauthentication_window` (10 min), `touch_interval` (60 s);
- `extend_sessions` (false), `extend_after` (24 h), `max_session_age` (90 d);
- `clear_session_keys` (`["_csrf_token"]`), `clear_site_data` (true).

#### Scenario: Overriding a lifetime
- **WHEN** `session_lifetime` is set to 3600
- **THEN** new non-remembered sessions expire one hour after sign-in

### Requirement: Remember-me settings
The provider SHALL accept the following settings, with defaults: `remember_for` (30 d),
`remember_idle_timeout` (nil), `remember_cookie` (`"mankai_auth_remember"`),
`remember_cookie_domain` (nil), `remember_cookie_path` (`"/"`), and `cookie_secure` (`:auto` or
`true`).

#### Scenario: An invalid cookie_secure value
- **WHEN** `cookie_secure` is `false`
- **THEN** `prepare` raises `ConfigurationError`, because an insecure cookie can't be configured

### Requirement: Account flow settings
The provider SHALL accept the following settings, with defaults:

- lockout: `maximum_attempts` (10), `unlock_in` (1 h), `unlock_strategy` (`:both`);
- other flows: `allow_unconfirmed_for` (0), `notify_unknown_recipients` (false);
- redirects: `allowed_return_urls` (`[]`), `default_return_to` (`"/"`);
- token lifetimes: those listed in `auth/tokens`.

#### Scenario: An invalid unlock strategy
- **WHEN** `unlock_strategy` is `:never`
- **THEN** `prepare` raises `ConfigurationError`

### Requirement: Components per feature
The provider SHALL register only the components of enabled features, as listed in design.md.

#### Scenario: Recovery disabled
- **WHEN** `features` omits `:recovery`
- **THEN** `auth.request_reset` and `auth.reset_password` are not registered

#### Scenario: Always-on components
- **WHEN** the provider starts with any valid configuration
- **THEN** `auth.store`, `auth.passwords`, `auth.tokens`, `auth.return_to`, `auth.authenticate`, `auth.session`, `auth.current`, `auth.change_password`, `auth.change_email`, `auth.delete_account`, `auth.cleanup` and the `auth.admin.*` operations are registered

### Requirement: Cheap and retry-safe start
Preparing or starting the provider SHALL NOT query the store, open extra DB pools or connections,
start threads (`Thread.list.size` unchanged), compute a password hash or call the network. If
`start` raises partway through (for example in a custom factory), it SHALL leave no half-initialized
state so a subsequent `start` retry succeeds.

#### Scenario: Booting without a database
- **WHEN** the provider starts with an SQL store whose database is unreachable
- **THEN** start succeeds, `Thread.list.size` is unchanged, and the first operation that needs the store fails

### Requirement: Stopping
The provider SHALL define an idempotent `stop`, which releases only provider-owned resources
acquired after start. `stop` SHALL NOT close or disconnect caller-owned or shared app/slice stores
or database pools.

#### Scenario: Stopping twice
- **WHEN** `stop` is called twice
- **THEN** neither call raises

#### Scenario: Shared store across slices
- **WHEN** a slice's `:auth` provider shares the app's database gateway and the slice stops
- **THEN** the shared database connection remains open for the app and other slices

### Requirement: Use without Hanami
The operations, store, hasher, tokens and rate limiters SHALL be constructible with plain Ruby
keyword arguments (documented in the gem README) and SHALL NOT reference Hanami constants.

#### Scenario: A plain Ruby sign-in check
- **WHEN** a script builds `Mankai::Auth::Authenticate` with a memory store, a hasher and a limiter, without Hanami loaded
- **THEN** it returns `Success(Principal)` for a correct password

### Requirement: Slices
Each slice that registers its own `:auth` provider SHALL get independent components, session key,
remember cookie, slice-prefixed settings (for example `ADMIN__AUTH_SECRET`) and store tables.
Internal objects SHALL NOT be shared between providers, and booting a subset of slices with
`HANAMI_SLICES` SHALL NOT require other slices' `:auth` providers.

#### Scenario: Admin and user sessions side by side
- **WHEN** the app and an `admin` slice each register `:auth` with different `session_key`s, and a user signs in to both
- **THEN** signing out of one leaves the other session signed in
