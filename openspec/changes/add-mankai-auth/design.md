# Design

## Context

See proposal.md for the motivation. These two gems follow the patterns already in the repo:

- **Provider source.** It has the same shape as
  `gems/mankai-sockets/lib/mankai/sockets/provider_source.rb`: settings, validation, a `start`
  that only builds objects, an optional `logger` and `notifications` found by container key, and
  `register` calls under a namespace.
- **Store split.** The core gem defines the store interface and a memory store. The SQL gem
  supplies a factory. This follows mankai-cache and mankai-cache-sql, including both shared RSpec
  store examples (`lib/mankai/auth/testing/store_examples.rb`) and a Minitest store contract module
  (`lib/mankai/auth/testing/store_contract.rb`).
- **Signed tokens.** The format is copied from `gems/mankai-sockets/lib/mankai/sockets/tokens.rb`
  (base64url payload, HMAC-SHA256, `Rack::Utils.secure_compare`) and extended with a version,
  per-purpose keys and key rotation. It's copied, not shared (principle 18).
- **Migrations.** `Migration.render`, `.install` and `.apply` work like
  `gems/mankai-cache-sql/lib/mankai/cache/sql/migration.rb`, with an ERB template that uses
  `create_table?`, strict `table_prefix` (`/^[a-z_][a-z0-9_]*$/`) and `migration_dsl`
  (`%w[ROM::SQL Sequel]`) validation, and `Migration.apply` building `Sequel.migration` directly in
  Ruby (never `eval`). `mankai-auth-sql` also exposes `Hanami::Diagnostics`
  (`spec.metadata["hanami_diagnostics"] = "lib/mankai/auth/sql/hanami_diagnostics.rb"`, Zeitwerk-ignored)
  with `Mankai::Auth::SQL::Diagnostics::MissingTables`.
- **CLI.** It loads only when `Hanami::CLI::Commands::App::Command` is defined. The SQL gem
  registers an installer for `sql`, as the jobs gems do with `CLI.installers[:sql]`.
- **IDs.** These are mankai-id `IdType`s: `acct` gives `acct_<ulid>` (31 characters), `idn` gives
  `idn_<ulid>` (30) and `ses` gives `ses_<ulid>` (30). Column sizes come from `IdType#length`.

PRINCIPLES.md applies throughout. Its review checklist is the acceptance bar.

## Goals / Non-Goals

**Goals:**

- Cover the account features a typical app needs, with protection against email enumeration
  always on:
  - sign-in with a password, registration, recovery and remember me;
  - validation, confirmation, lockout and idle timeout;
  - HTTP authentication.
- Keep every security decision inside the gem. The code the installer generates only parses
  input, calls an operation and renders or redirects.
- Run everything except Rack session handling and the CLI without Hanami. Operations never see a
  Rack request.
- Leave room in the schema and the `Principal` value for OIDC, multi-factor authentication and
  step-up authentication, so no breaking migration is needed later.

**Non-Goals.** Everything below is listed under Future Changes unless noted.

- OIDC or OAuth2 sign-in. The schema and store methods for identities exist now, but nothing in
  this change creates identities.
- TOTP, passkeys and recovery codes.
- Sign-in links or one-time codes sent by email. These need a one-time-code table.
- Acting as an OAuth or OIDC provider.
- Bearer tokens and JSON API flows.
- Usernames, phone numbers, or several emails per account.
- Any network call other than the `:hibp` breach check. The gem never calls the network at boot.
- A stored audit log. Events cover this, and apps can persist them. *Not planned.*
- Warning the user that the next attempt will lock the account, because it would reveal that
  the account exists. *Not planned.*
- Expiring passwords or forbidding reuse of earlier passwords, which NIST SP 800-63B advises
  against. *Not planned.*

## Decisions

### Wiring: one provider, the `auth.` namespace

```ruby
# config/providers/auth.rb
Hanami.app.register_provider(:auth, namespace: true, from: :mankai_auth) do
  configure do |config|
    config.store        = Mankai::Auth::SQL.store(gateway: "db.gateway")   # or :memory
    config.secret_keys  = [target["settings"].auth_secret]   # first signs; all verify
    config.features     = %i[registration recovery confirmation lockout remember timeout]
    config.notifier     = "operations.auth.deliver"          # container key, looked up per call
    config.rate_limiter = Mankai::Auth::RateLimiters::Cache.factory(cache_key: "cache") # or :none
    config.breach_check = :hibp                              # or a container key, or :none
  end
end
```

The provider lifecycle:

- **`prepare`** validates every setting (required keys, types, numeric bounds, allowed enums,
  `table_prefix` syntax), requires the configured hasher gem(s) with an exact `LoadError#path`
  guard, and registers every `mankai.auth.*` event up front on the notifications bus when present.
  Every configuration error, including a missing gem, is raised here before any component is
  registered.
- **`start`** only builds objects and registers them. It runs 0 DB queries, makes 0 network calls,
  spawns 0 threads (`Thread.list.size` unchanged), opens 0 extra DB pools, and is retry-safe if a
  factory raises partway through.
- **`stop`** releases only provider-owned resources (such as clearing internal caches) and is
  idempotent. It never closes or disconnects caller-owned or shared app/slice DB pools or stores.

Neither `prepare` nor `start` touches the database or the network.

A slice builds its own limiter, store and so on in its own provider file (reading slice-prefixed
settings such as `ADMIN__AUTH_SECRET` via `target["settings"]`). Internal objects are never shared
between providers. Slices share data only through the stores and caches the app points them at, and
booting under `HANAMI_SLICES=<slice>` works without loading other slices' providers.

### Settings

Every setting, with its default. "Required" means `prepare` raises `ConfigurationError` when it's
unset.

| Group | Setting | Default |
|---|---|---|
| Required | `store` | required: `:memory`, a store object, or a factory such as `Mankai::Auth::SQL.store(...)` |
| Required | `secret_keys` | required: a String or an Array of Strings of 32 bytes or more |
| Required | `features` | required: an Array drawn from `:registration`, `:recovery`, `:confirmation`, `:lockout`, `:remember`, `:timeout`, `:http_basic` |
| Required | `rate_limiter` | required: a limiter, a factory, or `:none` |
| Required | `breach_check` | required: `:hibp`, a container key, or `:none` |
| Wiring | `notifier` | `nil`. Required with `:recovery`, `:confirmation`, or `:lockout` unless `unlock_strategy` is `:time` |
| Wiring | `sign_up_guard` | `nil`, or a container key resolved on each call |
| Wiring | `logger_key` | `"logger"` |
| Wiring | `notifications_key` | `"notifications"` |
| Wiring | `clock` | `-> { Time.now.utc }` |
| Hashing | `hasher` | `:argon2id`. Also `:bcrypt`, or an object |
| Hashing | `hasher_options` | `{}` |
| Hashing | `legacy_hashers` | `[]`. For example `[:bcrypt]` |
| Hashing | `pepper` | `nil`. An HMAC key for the main hasher |
| Hashing | `legacy_pepper` | `nil`. Appended to the password for legacy bcrypt, Devise's scheme |
| Password policy | `password_min_length` | 15 |
| Password policy | `password_max_length` | 128 |
| Breach check | `max_breaches` | 0 |
| Breach check | `breach_check_timeout` | 2 s |
| Breach check | `breach_check_fail_closed` | false |
| Breach check | `breach_check_cache_ttl` | 1 h |
| Breach check | `breach_check_cache_key` | `nil` (in-process cache) |
| Rate limiting | `rate_limits` | `{}`. Per-bucket `limit` and `period` overrides |
| Rate limiting | `rate_limiter_fail_closed` | false |
| Sessions | `session_key` | `"mankai.auth"` |
| Sessions | `session_lifetime` | 24 h |
| Sessions | `idle_timeout` | 30 min (with `:timeout`) |
| Sessions | `reauthentication_window` | 10 min |
| Sessions | `touch_interval` | 60 s |
| Sessions | `extend_sessions` | false |
| Sessions | `extend_after` | 24 h |
| Sessions | `max_session_age` | 90 d |
| Sessions | `clear_session_keys` | `["_csrf_token"]` |
| Sessions | `clear_site_data` | true |
| Remember me | `remember_for` | 30 d |
| Remember me | `remember_idle_timeout` | `nil` (no idle limit for remembered sessions) |
| Remember me | `remember_cookie` | `"mankai_auth_remember"` |
| Remember me | `remember_cookie_domain` | `nil` (host-only) |
| Remember me | `remember_cookie_path` | `"/"` |
| Remember me | `cookie_secure` | `:auto` (Secure on HTTPS). Also `true` |
| Lockout | `maximum_attempts` | 10 |
| Lockout | `unlock_in` | 1 h |
| Lockout | `unlock_strategy` | `:both`. Also `:email` or `:time` |
| Confirmation | `allow_unconfirmed_for` | 0 |
| Recovery | `notify_unknown_recipients` | false |
| Token lifetimes | `reset_password_within` | 1 h |
| Token lifetimes | `invitation_within` | 7 d |
| Token lifetimes | `confirm_within` | 3 d |
| Token lifetimes | `email_change_within` | 1 d |
| Token lifetimes | `unlock_within` | 1 d |
| Redirects | `allowed_return_urls` | `[]` |
| Redirects | `default_return_to` | `"/"` |

### Components

These are registered under `auth.`:

| Key | Type | Registered when |
|---|---|---|
| `auth.store` | store | always |
| `auth.passwords` | hasher facade: `hash`, `verify`, `needs_rehash?` | always |
| `auth.tokens` | `issue(purpose, account_id)` and `verify(purpose, token)` | always |
| `auth.return_to` | a `ReturnTo` built from `allowed_return_urls` and `default_return_to` | always |
| `auth.authenticate` | operation | always |
| `auth.change_password` | operation | always |
| `auth.change_email` | operation | always |
| `auth.delete_account` | operation | always |
| `auth.session` | session manager: `sign_in`, `sign_out`, `sign_out_everywhere`, `revoke`, `list`, `history`, `reauthenticate` | always |
| `auth.current` | `call(request, response = nil)` returns `Success(Principal)` or a `Failure` | always |
| `auth.cleanup` | deletes, in batches, sessions that ended more than `older_than` ago (required argument) | always |
| `auth.admin.create_account`, `.disable`, `.enable`, `.unlock`, `.revoke_sessions`, `.force_reset`, `.issue_recovery_token`, `.import_account` | operations | always |
| `auth.sign_up` | operation | `:registration` |
| `auth.request_reset`, `auth.reset_password` | operations | `:recovery` |
| `auth.confirm`, `auth.resend_confirmation` | operations | `:confirmation` |
| `auth.request_unlock`, `auth.unlock` | operations | `:lockout` |
| `auth.remember` | cookie helper: `remember`, `forget`, `restore` | `:remember` |
| `auth.http_basic` | `call(request)` returns `Success(Principal)` or a `Failure` | `:http_basic` |

Password sign-in is always on, because it's the only sign-in method in this change. `:timeout`
turns on the idle timeout. Invitations, `force_reset` deliveries and `issue_recovery_token` all
finish through `auth.reset_password`, so they raise `ConfigurationError` when `:recovery` is off.

Internal objects are built once in `start` and passed to the constructors above:

- the store, resolved from the configured value;
- the hasher;
- the key ring (derived keys);
- the rate limiter;
- the instrumenter, a no-op (`Instrumenter::NULL`) when the app has no `notifications`;
- the wall clock (`clock`, default `-> { Time.now.utc }`) and injectable monotonic clock
  (`Process.clock_gettime(Process::CLOCK_MONOTONIC)`);
- the id types;
- a `Policy` value holding every limit and lifetime.

Operations take plain keyword arguments plus `client:`, a `Mankai::Auth::Client` (`ip`,
`user_agent`), for rate limiting and session metadata. Generated actions build it with
`Mankai::Auth::Client.from_rack(request)`. This keeps operations free of Rack (principles 6 and
12).

**Concurrency, locks, and clocks (principle 3):**
- Lazily computed per-instance shared state is each guarded by an instance `Mutex` (never
  class/module mutable state): the dummy hash on the hasher, the once-per-`Session`-instance
  insecure-cookie warning flag on `Session`, and the breach-check LRU cache on the HIBP checker.
- Locks are **never** held across slow I/O, password hashing, or user callbacks: dummy hash
  computation runs outside the lock (or via lock-free compute + compare-and-set under mutex), HIBP
  `net/http` requests run outside the LRU mutex, and `Stores::Memory#transaction` releases or
  scopes locking so user notifier callbacks cannot deadlock or block unrelated threads.
- **Clocks:** Persisted timestamps, session expiry/idle windows, and token `exp` claims use the
  configured UTC wall clock (`clock`). Elapsed durations (`duration` event payloads),
  `RateLimiters::Memory` sliding/fixed windows, and in-process HIBP LRU TTLs use
  `Process.clock_gettime(Process::CLOCK_MONOTONIC)` (injectable for sleep-free unit specs).
- Stateful stores, limiters, and caches reset or re-initialize safely after `Process.fork`.

### Value objects (all `Data.define`, frozen)

| Value | Fields |
|---|---|
| `Account` | `id`, `email`, `pending_email`, `confirmed_at`, `failed_attempts`, `locked_until`, `disabled_at`, `created_at`, `updated_at`. Predicates: `confirmed?`, `locked?(now)`, `disabled?` |
| `Session` | `id`, `account_id`, `created_at`, `authenticated_at`, `last_seen_at`, `expires_at`, `revoked_at`, `revoke_reason`, `remember`, `ip`, `user_agent`, `methods`, `assurance_level`. Predicate: `active?(now)` |
| `Principal` | `account_id`, `session_id` (nil for HTTP Basic), `authenticated_at`, `methods`, `assurance_level`. Method: `recently_authenticated?(now, window)` |
| `AuthMethod` | `method` (`:password` in this change), `completed_at`, `assurance_level`. A session's and a principal's `methods` is an ordered Array of these |
| `Identity` | `id`, `account_id`, `provider`, `subject`, `email`, `email_verified`, `created_at`, `updated_at`, `last_used_at` |
| `Delivery` | `kind`, `account_id`, `email` (the address to send to). Never a token |
| `Registration` | `status` (`:created` or `:already_registered`), `account` (`nil` when already registered) |
| `Client` | `ip`, `user_agent` |
| `Policy` | Frozen `Data.define` holding validated password, session, remember-me, lockout, confirmation, token-lifetime, redirect, and rate-limit settings |

Stores return these values, never hashes (principle 4). Enumerated values, such as revoke reasons
and delivery kinds, are Symbols in Ruby and Strings in storage. Constructors defensively
`dup.freeze` caller-supplied collections (`methods`, `allowed_return_urls`, `clear_session_keys`,
`secret_keys`) without mutating caller objects in place, and components holding secrets (`KeyRing`,
`Hasher`, `ProviderSource`) redact `secret_keys`, `pepper`, `legacy_pepper`, and raw tokens in
`#inspect`.

### Schema

All tables use the prefix `mankai_auth_`, configurable per slice and validated against
`/\A[a-z_][a-z0-9_]*\z/` (principle 17). IDs are `String` columns. Times are `Time` columns, with
microseconds on MySQL and MariaDB as in jobs-sql. There's no tokens table, because tokens are
stateless. On SQLite connections without `busy_handler_timeout` configured, `mankai-auth-sql` logs
a structured advisory warning once per store instance. `mankai-auth-sql` also ships
`Mankai::Auth::SQL::Diagnostics::MissingTables` matching `*_accounts`, `*_passwords`,
`*_identities`, and `*_sessions` across SQLite, PostgreSQL, MySQL, and MariaDB.

**`mankai_auth_accounts`**

| Column | Type | Notes |
|---|---|---|
| `id` | String(31) PK | `acct_…` |
| `email` | String(254) null, unique | normalized. `NULL` is reserved for future OIDC-only accounts |
| `pending_email` | String(254) null | email change waiting for confirmation |
| `confirmed_at` | Time null | |
| `failed_attempts` | Integer not null default 0 | |
| `locked_until` | Time null | |
| `disabled_at` | Time null | |
| `created_at`, `updated_at` | Time not null | |

**`mankai_auth_passwords`**

| Column | Type | Notes |
|---|---|---|
| `account_id` | String(31) PK, FK to accounts, cascade | zero or one per account |
| `password_hash` | String(255) not null | PHC or modular-crypt string (`$argon2id$…`, `$2a$…`) |
| `created_at`, `updated_at` | Time not null | |

**`mankai_auth_identities`**

| Column | Type | Notes |
|---|---|---|
| `id` | String(30) PK | `idn_…` |
| `account_id` | String(31) not null, FK cascade, indexed | |
| `provider` | String(64) not null | |
| `subject` | String(255) not null | unique together with `provider` |
| `email` | String(254) null | |
| `email_verified` | Boolean not null default false | |
| `created_at`, `updated_at` | Time not null | |
| `last_used_at` | Time null | |

**`mankai_auth_sessions`**

| Column | Type | Notes |
|---|---|---|
| `id` | String(30) PK | `ses_…` |
| `account_id` | String(31) not null, FK cascade | indexed together with `revoked_at` |
| `token_digest` | String(64) not null, unique | hex SHA-256 of the raw 32-byte token |
| `created_at`, `authenticated_at`, `last_seen_at`, `expires_at` | Time not null | `expires_at` is indexed, for cleanup |
| `revoked_at` | Time null, indexed | null means the session hasn't been revoked |
| `revoke_reason` | String(32) null | `signed_out`, `replaced`, `revoked`, `signed_out_everywhere`, `password_changed`, `password_reset`, `disabled`, `locked`, `admin`, `expired` or `idle` |
| `remember` | Boolean not null default false | |
| `ip` | String(45) null | |
| `user_agent` | String(255) null, truncated | |
| `methods` | Text not null | JSON array of `{"m": method, "at": completed_at_iso8601_us, "aal": level}`, appended on reauthentication |
| `assurance_level` | Integer not null default 1 | |

Deletes remove child rows explicitly as well as through the foreign keys, so they work on SQLite
connections without `PRAGMA foreign_keys`.

*Alternatives considered:*

- **Password hash as a nullable column on accounts.** Rejected. A separate table keeps hashes out
  of every account read, and gives the rule "one table per sign-in method" for TOTP and passkeys
  later.
- **Credential columns on the app's users table.** Rejected under principles 6 and 12.

### Sessions are database rows; the Rack session holds only the token

**Sign in.** `sign_in(request, response, principal, client:, remember: false)` does the following.
Passing `remember: true` without `:remember` enabled raises `ConfigurationError`.

1. Generate 32 random bytes, encoded base64url, as the session token.
2. Insert a session row with the token's SHA-256 digest, `expires_at` (now plus
   `session_lifetime`, or plus `remember_for` when remembered), the methods and the client
   information.
3. Write the raw token to `request.session[session_key]`, and set the Rack option that renews the
   session ID (against session fixation).
4. Delete the keys listed in `clear_session_keys` (by default `_csrf_token`, Hanami's CSRF key),
   so a new CSRF token is issued after sign-in.
5. Write the remember cookie through `response`. Hanami's `Response` is a `Rack::Response`, so no
   Hanami constant is needed.
6. Revoke any earlier session of this browser, found through the token that was in `session_key`,
   with reason `replaced`.
7. Replace the request's cached principal.

**Ended sessions are kept.** Every way a session ends sets `revoked_at` and `revoke_reason` and
keeps the row: sign-out, revoke, sign-out-everywhere, password change or reset, disable, lock,
admin action, and expiry or idle timeout detected on use.

- **History.** `auth.session.history` lists both active and ended sessions. This supports a
  "recent activity" page and investigations after an incident.
- **What's still deleted.** Only `delete_account` (with the account) and the explicit
  `auth.cleanup.call(older_than:)` delete session rows. Retention is the app's decision: nothing
  is deleted automatically, and `older_than` has no default.
- **Active sessions.** An active session is one with `revoked_at` null and `expires_at` in the
  future. Lists and lookups check both.
- **Revoking someone else's session.** `revoke(principal, session_id)` loads the session with the
  store's `find_session(id)` and returns `Failure(:not_found)` unless it belongs to the
  principal's account.

*Alternative considered:* deleting rows when a session ends, which was the earlier design. It
keeps the table small, but it loses the history.

**Current principal.** `auth.current.call(request, response = nil)` does the following:

1. It reads the token from the Rack session. If there's none, it tries `auth.remember.restore`
   (passing `response` so an invalid remember cookie can be deleted when `response` is given).
   Restore accepts only an active, remembered row, and renews the Rack session ID.
2. It looks up the row by digest, and fails if the row is missing, revoked or expired.
3. It checks the idle timeout against `last_seen_at`: `idle_timeout` for normal sessions,
   `remember_idle_timeout` for remembered ones.
4. It checks that the account is neither disabled nor locked.
5. It updates `last_seen_at` at most once per `touch_interval` (60 s by default).
6. With `extend_sessions`, it extends the session (see below), refreshing the remember cookie on
   `response` when `response` is provided.
7. It caches the `Principal` in `request.env["mankai.auth.principal.<session_key>"]` for the rest
   of the request. That's per-request state stored on the request, which principle 3 allows.
   `sign_in` and `sign_out` replace or clear the cached value.

Actions, `before` callbacks, and optional middleware pass `(request, response)` so remember-cookie
refresh and invalid-cookie deletion work cleanly under Rack 3 (via `response.cookies` on
`Hanami::Action::Response` or `Rack::Utils.set_cookie_header!` / `delete_cookie_header!` on
`response.headers`). Read-only callers such as views may call `auth.current.call(request)` without
`response`, hitting the per-request cache without mutating cookies.

**Extension.** A session's lifetime is `remember_for` when remembered, and `session_lifetime`
otherwise. The last extension time is derived, so no extra column is needed: it's
`expires_at - lifetime`. When `now - (expires_at - lifetime) >= extend_after`, `expires_at` becomes
`min(now + lifetime, created_at + max_session_age)`. When `response` is provided, the remember
cookie is refreshed with the new expiry.

*Alternative considered:* keeping only the account ID and an epoch counter in the cookie. It was
rejected because sessions couldn't be listed or revoked one by one, and stolen cookies couldn't
be detected.

**Remember me.** A separate cookie (`remember_cookie`, default `mankai_auth_remember`) holds the
same raw token as a session row with `remember: true`. The cookie is unsigned, because the token
is 256 random bits and useless without its row. It has these attributes:

- `HttpOnly` and `SameSite=Lax`;
- `Secure` on HTTPS, or always with `cookie_secure: true`;
- host-only unless `remember_cookie_domain` is set;
- it lasts `remember_for`.

Remembered sessions aren't subject to `idle_timeout`, which would defeat remember me. Apps can set
`remember_idle_timeout` to limit them.

**Recent sign-in.** These operations take the `Principal` and return
`Failure(:reauthentication_required)` when `now - authenticated_at > reauthentication_window`
(10 minutes by default):

- `change_password`;
- `change_email`;
- `delete_account`;
- linking and unlinking identities, in a later change.

Signing out other sessions (`revoke` and `sign_out_everywhere`) doesn't need a recent sign-in. It
only protects the account. An attacker who can do it can already be locked out by the owner
changing the password, which does need a recent sign-in.

`auth.session.reauthenticate(request, principal, password:, client:)` checks the password, limited
by `reauthenticate_account`. With `:lockout`, a wrong password counts as a failed attempt. On
success it sets `authenticated_at` to now and appends an `AuthMethod`. A locked or disabled
account gets `Failure(:locked)` or `Failure(:disabled)`.

**Cookie safety warning.** The first time a `Session` instance handles an HTTPS request whose
`rack.session.options` lack `secure: true`, it logs a structured warning once per `Session`
instance (guarded by an instance mutex, never class/module mutable state, using
`logger.tagged("mankai-auth")` with stdlib fallback and never `Kernel#warn`) saying how to fix
the app's session configuration. It changes nothing (principles 1, 2, 7, 13, and 17).

### Stateless tokens: format, keys and fingerprints

- **Format.** `v1.<payload>.<mac>`. Tokens longer than 2,048 bytes are rejected immediately with
  `Failure(:invalid)` before Base64 or JSON decoding. The payload is base64url JSON:
  `{"p": purpose, "a": account_id, "e": exp_unix, "f": fingerprint}`. The MAC is base64url
  `HMAC-SHA256(key(purpose, i), "v1." + payload)`.
- **Keys.** `key(purpose, i) = HKDF-SHA256(ikm: secret_keys[i], salt: "mankai-auth",
  info: "mankai-auth:v1:" + purpose, length: 32)`, using `OpenSSL::KDF.hkdf`. Tokens are signed
  with `i = 0` and verified with every key in the ring, which is how keys rotate. The fingerprint
  key is derived the same way, with purpose `fingerprint`. Both MAC and fingerprint comparisons use
  `Rack::Utils.secure_compare`.
- **Fingerprint.** The first 16 bytes of `HMAC-SHA256(fingerprint_key, state)`, encoded base64url.
  The state for each purpose:

| Purpose | State fingerprinted | Lifetime setting (default) | Stops working when |
|---|---|---|---|
| `reset_password` | `account_id` + `email` + `password_hash` (or `"-"`) | `reset_password_within` (1 h) | the hash or the email changes |
| `invitation` | the same as `reset_password` | `invitation_within` (7 d) | a password is set |
| `confirmation` | `email` + `confirmed_at` | `confirm_within` (3 d) | the account is confirmed or the email changes |
| `email_change` | `email` + `pending_email` | `email_change_within` (1 d) | the change completes or is replaced |
| `unlock` | `locked_until` (ISO 8601, µs) | `unlock_within` (1 d) | the lock ends or is renewed |

- **Results.** `auth.tokens.verify(purpose, token)` returns one of:
  - `Success(account_id)`;
  - `Failure(:invalid)`, for a bad format, MAC, purpose or version;
  - `Failure(:expired)`;
  - `Failure(:stale)`, when the fingerprint doesn't match or the account is missing.
- **Issuing.** `auth.tokens.issue(purpose, account_id)` loads the current state and returns
  `Success(token)`, or `Failure(:not_found)`.
- **Atomic single use.** An operation that consumes a token runs in a transaction. It re-reads the
  state and writes with a compare-and-set on the fingerprinted fields:
  - `set_password_hash(..., expected:)`;
  - `update_account(..., expected:)`.

  If two submissions race, one succeeds and the other gets `Failure(:stale)`.

*Alternatives considered:*

- **JWT.** Only this server verifies these tokens, and JWT adds algorithm-confusion and `none`
  risks.
- **Stored token digests.** These need a table and cleanup. A fingerprint gives the same single
  use for these purposes. It can't give single use to sign-in links, which is why those are out
  of scope.

### The notifier never sees a token

Operations call `container[config.notifier].call(delivery)` after their writes, inside the
operation's transaction (with `Stores::Memory` committing or rolling back copy-on-write state
without holding a global monitor across the user notifier callback). Each kind has a recipient and,
if it needs one, a token purpose:

| Kind | Sent to | Token purpose the job issues |
|---|---|---|
| `:confirmation` | `email` | `:confirmation` |
| `:reset_password` | `email` | `:reset_password` |
| `:invitation` | `email` | `:invitation` |
| `:unlock` | `email` | `:unlock` |
| `:email_change_confirmation` | the new address (`pending_email`) | `:email_change` |
| `:email_changed` | the old address | none |
| `:password_changed` | `email` | none |
| `:already_registered` | the address that was used | none |
| `:reset_unknown_email` | the unregistered address (`account_id` nil) | none |

The app's notifier (generated as `app/operations/auth/deliver.rb`) typically enqueues a
mankai-jobs job with `kind`, `account_id` and `email`. The job uses `Delivery#email` as the
recipient. When the kind has a token purpose, it calls `auth.tokens.issue`, and then sends the
mail. Tokens therefore never sit in the jobs table. With jobs-sql's default
`in_transaction: :join`, a rolled-back sign-up sends nothing.

### Password hashing

- **Algorithms.** `hasher: :argon2id` (the default) uses the `argon2` gem, with parameters
  m=19 MiB, t=2, p=1, configurable through `hasher_options`. `:bcrypt` uses the `bcrypt` gem,
  cost 12. An object responding to `hash`, `verify` and `needs_rehash?` is also accepted.
- **Input.** The main hasher hashes and verifies the NFKC-normalized password, after applying
  `pepper` if one is set (`HMAC-SHA256(pepper, password)`).
- **Legacy hashers.** `legacy_hashers: [:bcrypt]` verifies the raw input. When `legacy_pepper` is
  set, it first appends it as `password + legacy_pepper`, which is Devise's scheme. When a legacy
  hash verifies, the password is rehashed with the main hasher in the same request.
- **Gem dependencies.** The hasher gems aren't gem dependencies. When the configured gem can't be
  required (checked with an exact `LoadError#path` guard so transitive load errors aren't masked),
  `prepare` fails with `ConfigurationError` naming the line to add to the Gemfile.
- **Equal timing.** A dummy hash is computed once, at first use, outside the lock (storing the
  result under an instance mutex). It's verified for unknown emails, accounts without a password,
  and locked or disabled accounts, so timing is equal (principle 9: not computed at boot). Sign-up
  also hashes the password before checking whether the email exists, so a taken email takes as long
  as a new one.
- **Policy.** Length must be between `password_min_length` (15) and `password_max_length` (128)
  characters, after Unicode NFKC normalization. There are no composition rules. The password must
  not contain the email's local part, and must not be within Levenshtein distance 3 of it. The
  bcrypt hasher also rejects passwords over 72 bytes instead of truncating them.
- **Breach check.** It's required, and runs last:
  - `:hibp` uses the k-anonymity range API: SHA-1, a 5-character prefix, `Add-Padding: true`,
    `net/http` (executed outside the LRU mutex), `breach_check_timeout`, bounded response size
    (1 MiB max, plus bounded `Zlib::Inflate` if compressed), `CLOCK_MONOTONIC` LRU TTL, and
    `max_breaches`. By default it fails open on network errors, with an event.
    `breach_check_fail_closed` changes that.
  - A container key is resolved on each call; the resolved component implements
    `#call(password)` returning `true` when breached and `false` otherwise.
  - `:none` logs a structured warning at start.

  The network is never called at boot.

### Rate limiting is required

`rate_limiter` must be set to a limiter object, a factory called at start with a context holding
the container, or `:none`.

- **Limiter contract.** `call(bucket, key, limit:, period:, cost: 1)` returns
  `Success(remaining)` or `Failure([:rate_limited, retry_after])` (single-argument tuple, matched
  as `in Failure[:rate_limited, retry_after]`). With `cost: 0` it only checks, without counting.
- **Keys.** These are hex SHA-256 digests of the IP, the normalized email or the account ID, so
  limiter stores never hold raw personal data.
- **Built-in limiters.**
  - `RateLimiters::Memory.new(monotonic_clock: ...)`: per process, guarded by a mutex, using
    `CLOCK_MONOTONIC` windows (injectable for sleep-free unit tests) and fork-safe reset, for
    development and tests.
  - `RateLimiters::Cache.factory(cache_key:)`: a factory that resolves the cache component from
    the container at first use. It counts with mankai-cache's `increment(key, amount, expires_in:)`
    in fixed windows.
  - `RateLimiters::Cache.new(cache:)` does the same in plain Ruby.
- **Opting out.** `:none` logs one structured warning at start.
- **Limiter errors.** These fail open with an event, unless `rate_limiter_fail_closed` is true. In
  that case the operation returns `Failure([:rate_limited, nil])`.
- **Buckets and defaults.** Each can be overridden in `rate_limits`:

| Bucket | Key | Limit | Counted |
|---|---|---|---|
| `sign_in_ip` | IP | 30 per 5 min | every attempt |
| `sign_in_email` | email | 10 per 15 min | every attempt |
| `sign_up_ip` | IP | 10 per hour | every attempt |
| `sign_up_email` | email | 5 per hour | every attempt |
| `reset_ip` | IP | 20 per hour | every request |
| `reset_email` | email | 5 per hour | every request |
| `confirmation_ip` | IP | 20 per hour | every request |
| `confirmation_email` | email | 5 per hour | every request |
| `unlock_ip` | IP | 20 per hour | every request |
| `unlock_email` | email | 5 per hour | every request |
| `change_email_account` | account ID | 5 per hour | every request |
| `reauthenticate_account` | account ID | 10 per 15 min | every attempt |
| `http_basic_failure_ip` | IP | 30 per 5 min | failures only |
| `http_basic_failure_email` | email | 10 per 15 min | failures only |

HTTP Basic checks its buckets with `cost: 0` before verifying, and counts only failed attempts.
Successful API requests therefore aren't throttled.

### Protection against email enumeration

- **Password reset, confirmation and unlock requests.** These always return `Success` and use
  the limiter the same way, whether or not the email exists.
- **Sign-up with `:confirmation` on.** A taken email returns
  `Success(Registration(status: :already_registered))`, and the existing account receives an
  `:already_registered` delivery. The generated action shows "check your email" in both cases, and
  the app creates its user record only for `:created`. Both paths hash the password, so timing is
  equal.
- **Sign-up without `:confirmation`.** It returns `Failure(:email_taken)`. Enumeration can't be
  avoided when the user is signed in immediately, and the docs say so.
- **Email change with `:confirmation` on.** A taken address returns the same `Success`. No
  pending change is recorded, and the address receives `:already_registered`.
- **Sign-in failures.** `authenticate` returns a precise reason for code and events:
  `:invalid_credentials`, `:locked`, `:disabled` or `:unconfirmed`. The generated actions show
  one generic message for all of them except `:unconfirmed`, which is only returned after a
  correct password.
- **Locked accounts** return `:locked` without verifying the real password, but after a dummy hash
  so timing is equal. A correct password therefore never reveals itself during a lock.

### Lockout is temporary

After `maximum_attempts` (10) consecutive failures, the account is locked:

1. `locked_until` is set to now plus `unlock_in` (1 h).
2. `failed_attempts` resets to 0.
3. The `mankai.auth.locked` event is emitted.
4. With `unlock_strategy` `:email` or `:both`, an `:unlock` delivery is sent. With `:time`, no
   delivery is sent, and `request_unlock` sends nothing.

With `:time` or `:both`, the lock ends by itself. A successful sign-in clears the counter, and an
expired lock. A password reset, an unlock link or `auth.admin.unlock` clears any lock. Failed sign-ins, HTTP Basic failures and failed
reauthentication all count.

The failure counter is incremented atomically. The SQL store runs
`UPDATE … SET failed_attempts = failed_attempts + 1` and re-reads the row in the same transaction,
because MySQL has no `RETURNING`.

**Denial-of-service trade-off.** Anyone who knows an email can lock that account again each time a
lock ends, since `sign_in_email` allows 10 attempts per 15 minutes. With `unlock_strategy: :email`,
the account stays locked until the owner uses the unlock link or resets the password. This is
inherent to per-account lockout. The docs explain it and recommend `:both`, a password reset, and
`sign_in_email` limits below `maximum_attempts` for apps where it matters.

### Transactions

`store.transaction { … }` is public. The SQL store uses the configured gateway's
`Sequel::Database#transaction`. That joins an outer transaction already open on the same database,
which is the app's ROM transaction when the gateway is the app's default. Every operation that
writes more than one row runs inside `store.transaction`. Generated sign-up puts the transaction
wrapping `auth.sign_up` and the app's `user_repo.create` inside an app `Dry::Operation` (for
example `app/operations/auth/sign_up.rb`), keeping the generated HTTP action thin (principle 6).

### Slices

A slice registers its own `:auth` provider. Keys are prefixed with the slice
(`admin:auth.current`). `hanami auth install --slice admin` generates code for that slice (reading
slice-prefixed settings such as `ADMIN__AUTH_SECRET` via `target["settings"]`) and prints a
provider with these values for it:

- `session_key` `mankai.auth.admin`;
- `remember_cookie` `admin_auth_remember`;
- store `table_prefix` `admin_auth_`;
- its own notifier key.

Sessions in different slices are independent. If a slice shares a DB gateway or store instance
with the app or another slice, `ProviderSource#stop` never closes or disconnects that shared
pool/store. Partial slice booting via `HANAMI_SLICES=<slice>` works without starting other slices'
providers.

### Installer

`hanami auth install [--slice NAME] [--backend sql|memory] [--skip-views]` validates `--slice NAME`
against `/\A[a-z_][a-z0-9_]*\z/` (principle 17), writes these files, and skips any that already
exist:

- **Actions:** sign in and out, sign up, password reset, confirmation, unlock, and account
  settings (change password, change email, sessions and history, revoke, reauthenticate, delete).
- **Views and templates.**
- **A base-action module:** `app/actions/auth/authentication.rb` (with `# auto_register: false` so
  Zeitwerk/Hanami container registration skips the mixin module), providing `require_account` and
  `current_principal` (calling `auth.current.call(request, response)`). `require_account` stores
  the return path through `auth.return_to`.
- **A sign-up operation:** `app/operations/auth/sign_up.rb` (`Dry::Operation`) wrapping
  `auth.sign_up` and app-level user creation in one transaction so the sign-up action remains thin.
- **A notifier:** `app/operations/auth/deliver.rb`. If mankai-jobs is bundled (checked via exact
  `LoadError#path`), it also writes a delivery job and enqueues it with `kind`, `account_id` and
  `email`. Otherwise it delivers inline.
- **A mailer and its templates**, if `hanami-mailer` is bundled (exact `LoadError#path` guard).
- **A locale file:** `config/i18n/en/auth.yml`.
- **The SQL migration**, through `CLI.installers[:sql]`, named after the table prefix, with an
  editable header comment explaining that the app owns the file.

It then prints the routes, the `auth_secret` setting, the provider file and the Gemfile additions
(the hasher gem). It never edits existing files (principle 8).

### Open redirects and emailed links

- **Return paths.** `auth.return_to` accepts only these:
  - a path that starts with a single `/` (not `//` or `/\`), contains no control characters, and
    still starts with a single `/` after percent-decoding and resolving dot segments;
  - an absolute URL that matches `allowed_return_urls` by scheme, host, port and path segment.

  Anything else returns `Failure(:unsafe_return_to)`, and the generated actions then redirect to
  `default_return_to`.
- **Emailed links.** Links only render a page on GET; the user submits a CSRF-protected form to
  act, so mail scanners that prefetch links can't consume them.

### Events

Every event is registered up front in `ProviderSource#prepare` (using a thread-safe
`Instrumenter#register`, and `Instrumenter::NULL` when no notifications bus is present). The
payload fields come only from the allow-list in `specs/auth/events`, and every `duration` field is
measured with `Process.clock_gettime(Process::CLOCK_MONOTONIC)`. All diagnostic warnings and error
logs use structured keyword arguments via `Hanami::UniversalLogger` (`logger.tagged("mankai-auth")`
with stdlib `Logger` fallback, zero `Kernel#warn`, zero secrets/tokens/PII). Every event is
documented 1:1 in `gems/mankai-auth/README.md`.

| Event | Published by | When | Payload |
|---|---|---|---|
| `authenticated` | `authenticate`, `http_basic` | password matched | `account_id`, `methods`, `duration` |
| `authentication_failed` | `authenticate`, `http_basic`, `session.reauthenticate` | any failure except rate limiting | `account_id` (nil if unknown), `reason`, `duration` |
| `signed_in` | `session.sign_in` | session created | `account_id`, `session_id`, `methods` |
| `signed_out` | `session.sign_out` | session revoked by sign-out | `account_id`, `session_id` |
| `session_revoked` | `revoke`, `sign_out_everywhere`, password change or reset, `admin.disable`, `admin.revoke_sessions`, `admin.force_reset`, `current` (disabled or locked account), sign-in replacement | once per call | `account_id`, `session_id` (one session) or `count` (bulk), `reason` |
| `session_expired` | `current` | expiry, idle timeout or the age cap detected | `account_id`, `session_id`, `reason` (`expired` or `idle`) |
| `session_extended` | `current` | expiry moved | `account_id`, `session_id` |
| `reauthenticated` | `session.reauthenticate` | success | `account_id`, `session_id` |
| `account_created` | `sign_up`, `admin.create_account` | account inserted | `account_id` |
| `account_imported` | `admin.import_account` | account inserted | `account_id` |
| `account_confirmed` | `confirm`, invitation acceptance, reset | `confirmed_at` set | `account_id` |
| `account_deleted` | `delete_account` | deleted | `account_id` |
| `account_disabled`, `account_enabled` | `admin.disable`, `admin.enable` | state changed | `account_id` |
| `sign_up_denied` | `sign_up` | the guard refused | `reason` |
| `locked`, `unlocked` | `authenticate`, `reauthenticate`, `http_basic`; `unlock`, `reset_password`, `admin.unlock` | lock set or cleared | `account_id` |
| `password_changed` | `change_password` | hash replaced | `account_id` |
| `password_reset` | `reset_password` | hash replaced from a token | `account_id` |
| `password_rehashed` | `authenticate`, `reauthenticate` | hash upgraded | `account_id` |
| `email_change_requested` | `change_email` | pending change recorded | `account_id` |
| `email_changed` | `change_email`, `confirm` | email replaced | `account_id` |
| `recovery_token_issued` | `admin.issue_recovery_token` | token returned | `account_id` |
| `delivery` | every operation calling the notifier | notifier returned | `account_id`, `kind` |
| `rate_limited` | any limited operation | limit hit | `bucket`, `retry_after` |
| `rate_limiter_error` | any limited operation | limiter raised | `bucket` |
| `breach_check_error` | the password policy | `:hibp` failed | `duration` |
| `hash_out_of_bounds` | the operation that verified or imported the hash (`authenticate`, `reauthenticate`, `http_basic`, `admin.import_account`) | a hash exceeded the bounds | `account_id` (nil on import) |

### Errors and failure reasons

- **Errors.** `Mankai::Auth::Error < StandardError` is the base class. It has these subclasses:
  - `ConfigurationError`, for boot and use mistakes (including invalid `gateway`, `table_prefix`,
    or setting types/bounds), with a fix in the message;
  - `StoreError`, wrapping unexpected database or adapter exceptions while preserving the original
    exception as `cause`.
  - Unknown keyword arguments passed directly to `Mankai::Auth::SQL.store(...)` raise Ruby's
    `ArgumentError` immediately at the call site; invalid option values raise `ConfigurationError`
    during `prepare`/`start` (or at direct construction).
- **Expected outcomes** are `Failure(reason)` or single-argument tuple `Failure([reason, details])`
  (pattern-matched as `in Failure[:invalid_input, errors]`, `in Failure[:rate_limited, retry_after]`,
  `in Failure[:sign_up_denied, reason]`). `dry-monads` `Failure(...)` accepts one positional
  argument, so two-argument `Failure(a, b)` is never used. `Failure([:invalid_input, errors])`
  carries dry-schema errors keyed by field (with `dry-schema` rules checking `hash.key?` rather
  than truthiness on optional fields).

### Additional hardening

Each of these is small, and each is turned on or off by a written setting.

- **`Clear-Site-Data` on sign-out.** It's set only over HTTPS, since browsers ignore it otherwise.
  Setting: `clear_site_data`, default true.
- **Bounded hash parameters.** The hasher parses a stored hash's parameters before verifying it.
  It refuses Argon2 above 1 GiB memory, 10 iterations or parallelism 16, and bcrypt above cost 16.
  A hostile or corrupted imported hash then can't exhaust memory or CPU.
- **Breach-check cache.** Range-API responses are cached per 5-character prefix for
  `breach_check_cache_ttl` (monotonic TTL). The in-process cache is an LRU of 10,000 entries
  behind a mutex (with HTTP calls running outside the lock and response bodies capped at 1 MiB
  plus bounded `Zlib::Inflate`), or the app's cache component via `breach_check_cache_key`.
- **Admin recovery token.** `auth.admin.issue_recovery_token` returns a token for support staff to
  hand over by another channel. It returns the token to the caller and never puts it in events or
  logs.
- **Account import.** `auth.admin.import_account` accepts an existing hash, but only one that the
  main or a legacy hasher recognizes within the bounds.
- **Sign-up guard.** One explicit container key, `sign_up_guard`, resolved on each call. The
  component implements `#call(email:, client:)` returning `Success(...)` or `Failure(reason)`. It's
  called before the existence check, so a denial looks the same for registered and new emails.
- **Session extension.** Optional, and capped at `created_at` plus `max_session_age`.
- **Remember-cookie domain and path.** The default is host-only, because a shared domain widens
  where the cookie is sent.
- **Method history.** The `methods` column holds the full list of authentication methods, each
  with its completion time. Step-up and MFA can then rely on it without a schema change.

### Security properties checklist

The finished gems must show each of these properties. Task 11.1 checks them.

- **Passwords**
  - Breached passwords are checked against Have I Been Pwned's range API, unless the app writes
    `:none`.
  - Passwords too similar to the email are rejected. There are no composition rules and no
    expiry.
- **Recent sign-in and revocation**
  - Changing the password or the email, and deleting the account, all need a recent sign-in.
  - A password reset, a password change or disabling an account revokes the account's other
    sessions.
- **Email ownership**
  - Unconfirmed accounts can't sign in after the grace period. A completed password reset
    confirms the email, because the reset link reached it.
  - An email change takes effect only once the new address is confirmed, and the old address is
    notified.
- **Enumeration**
  - Sign-up (with confirmation), reset, confirmation, unlock and email-change requests behave the
    same whether or not the email exists. This holds in timing too.
  - Notifying unknown recipients is opt-in.
- **Links and redirects**
  - Return paths are checked against open redirects.
  - Emailed links act only on a CSRF-protected POST.
  - Each token works once, even under concurrent submissions.
- **Cookies and keys**
  - Cookies are `HttpOnly` and `SameSite=Lax`, `Secure` on HTTPS, and there's a warning for an
    insecure session cookie.
  - Signing keys are derived per purpose and can be rotated.
- **Storage**
  - Session tokens and limiter keys are stored only as digests.
  - Ended sessions are kept for history, and their retention is opt-in.
  - The assurance level and method history are recorded for future step-up.
- **Throttling**
  - A rate limiter is required. Successful HTTP Basic requests aren't throttled.
  - Lockout is temporary.

## Risks / Trade-offs

- **A large security surface for a new gem.**
  - Keep the operations small.
  - Every spec scenario becomes a test.
  - Get an outside security review before 1.0.
  - Fill in `SECURITY.md` for reporting.
- **Generated code doesn't receive later fixes.** All decisions live in gem operations, and the
  generated actions only parse input and call operations. Changelog entries say when a
  regenerated template is recommended.
- **The sessions table grows without limit.** Ended sessions are kept until the app deletes them.
  - Lookups use the unique `token_digest` index, so growth doesn't slow them down.
  - The docs show a recurring mankai-jobs task calling `auth.cleanup.call(older_than: …)`.
  - The retention period is left to the app, since it often depends on law or policy.
- **A database read on every request to resolve the session.**
  - It's one indexed lookup by `token_digest`, and the principal is cached per request.
  - Writes to `last_seen_at` are throttled by `touch_interval`.
- **The memory rate limiter is per process.** The docs and boot log tell production apps to use
  `RateLimiters::Cache` with a shared store.
- **A memory-hard hash on every sign-in, at about 19 MiB.** The rate limits bound it. Parameters
  can be changed with `hasher_options`, and the docs list the cost of each setting.
- **Lockout can be abused to keep an account locked and permanently revokes active sessions on next
  use (intentional P17 trade-off).** See "Lockout is temporary". Revoking an active session when
  the account becomes locked stops a compromised session quickly, at the cost of DoS amplification
  when an attacker knows a user's email. The trade-off is documented, and the settings that soften
  it (`unlock_strategy: :both`, lowering `sign_in_email` below `maximum_attempts`) are listed.
- **Fail-open defaults for external rate-limiter and breach-check failures (intentional P17
  tension).** `rate_limiter_fail_closed` and `breach_check_fail_closed` default to `false` so a
  transient Redis/SQL cache hiccup or HIBP outage does not lock all users out of signing in or
  signing up; every failure emits an observable event (`rate_limiter_error` / `breach_check_error`)
  and structured warning, and security-sensitive apps can opt in to `true`.
- **UTC wall clock vs `CLOCK_MONOTONIC` boundary (intentional P3 distinction).** Persisted database
  timestamps (`expires_at`, `last_seen_at`, `locked_until`), session windows, and stateless token
  `exp` claims must be comparable across processes and restarts and therefore use the UTC wall
  clock (`clock`). Elapsed event `duration`, in-process `RateLimiters::Memory` windows, and
  in-process HIBP LRU TTLs use `CLOCK_MONOTONIC`.
- **Bare return values on read/inspection queries (intentional P5 pragmatic boundary).** Store read
  methods (`find_*`, `list_sessions`), `auth.session.list`, `auth.session.history`, and
  `auth.cleanup.call` return frozen values, arrays, `nil`, or integer counts directly rather than
  wrapping in `Success(...)`, while all state-changing and fallible operations return `Dry::Monads::Result`.
- **Remember-me non-rotation on restore & `cookie_secure: :auto` behind reverse proxies.**
  Restoring a session renews the Rack session ID while keeping the same remember token (so
  concurrent browser tabs don't race and invalidate each other). `cookie_secure: :auto` relies on
  Rack's `request.ssl?`; apps behind TLS-terminating reverse proxies must configure trusted
  `X-Forwarded-Proto` handling or set `cookie_secure: true` in production.
- **`rack` runtime dependency in `mankai-auth` (intentional P12 trade-off).** `mankai-auth` depends
  on `rack` (never `hanami`) for `Rack::Utils.secure_compare` and Rack 3 cookie header helpers.
  Core operations remain Rack-free and work in plain Ruby without Hanami.
- **Fingerprint tokens can't be revoked one at a time.** Changing the underlying state (setting a
  password, confirming, changing the email) or rotating `secret_keys` revokes them in bulk.
  Requesting a new reset doesn't revoke earlier ones. The docs say so.
- **Session-token secrecy depends on Rack session encryption.** Hanami's cookie store encrypts the
  session. The token alone is also useless without its row, and rows are revocable.

## Migration Plan

These are new gems; no existing app breaks. Release order: mankai-id (already shipped), then
mankai-auth 0.1.0, then mankai-auth-sql 0.1.0. A guide covers migrating from Devise:

1. Import each user with `auth.admin.import_account(email:, password_hash:, confirmed_at:,
   created_at:)`, taking the values from `users.email`, `encrypted_password` and
   `confirmed_at`.
2. Set `legacy_hashers: [:bcrypt]`, and `legacy_pepper` to Devise's pepper if one was configured.
3. Passwords are upgraded to Argon2id as users sign in.

Rollback means removing the provider and dropping the four tables.

## Future Changes

These are out of scope here. Each becomes its own OpenSpec change, in its own worktree. The
schema, the `AuthMethod` list and `assurance_level` already leave room for them.

| Change | Contents |
|---|---|
| `add-mankai-auth-passwordless` | Sign-in, sign-up and verification by emailed one-time code, and sign-in links sent by email. Both use a one-time-code table storing digests, attempt limits and expiry. Identifier-first sign-in. Then passkeys (WebAuthn) and device binding |
| `add-mankai-auth-mfa` | TOTP, recovery codes, assurance level 2, required assurance levels for settings and sessions, and step-up sign-in. Needs encryption of stored secrets at rest (AES-GCM or ChaCha20) |
| `add-mankai-auth-oidc` | OIDC and OAuth2 sign-in, and safe linking of duplicate credentials. It needs no change to the existing tables, but may add a table for provider tokens encrypted at rest |
| `add-mankai-auth-migration` | Legacy hash formats: scrypt and pbkdf2 through OpenSSL, the scrypt variant with a salt separator and signer key, md5-crypt, sha-crypt, SSHA and HMAC. Lazy migration through a `legacy_verifier` key |
| `add-mankai-auth-tokens` | Session tokens for API and mobile clients, JSON API flows, and caching session lookups across requests through mankai-cache |
| `add-mankai-auth-identifiers` | Usernames, phone numbers, and several verified emails per account, with SMS delivery |
| Smaller additions | `hanami auth calibrate` for Argon2 parameters, and an opt-in Have I Been Pwned check at sign-in that sets `breached` on the principal |
| A separate gem, later | Acting as an OAuth 2.0 and OIDC provider |
| A separate gem, much later | SAML, organizations and B2B single sign-on |

## Open Questions

- What the defaults for `session_lifetime` (24 h) and `remember_for` (30 d) should be. Changing
  them changes values only, not any behavior described in the specs.
- Whether the demo app uses the memory or the cache rate limiter. The cache limiter needs a
  shared store to be meaningful.
