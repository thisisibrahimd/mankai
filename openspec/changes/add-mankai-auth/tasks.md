# Tasks

Read `design.md` first. Every scenario in `specs/` becomes at least one RSpec example. Specs never
boot Hanami except under `spec/integration`. Each task's tests and YARD tags (`@api`, `@since
0.1.0`) land with that task.

## 1. Scaffolding

- [ ] 1.1 Create `gems/mankai-auth`, copying the mankai-cache layout. Include:
  - a gemspec with `authors = ["Mankai contributors"]`, `required_ruby_version = ">= 3.3"`, `metadata["rubygems_mfa_required"] = "true"`, explicit `files` excluding `spec/`, and runtime deps `dry-system`, `dry-monads`, `dry-schema`, `zeitwerk`, `rack`, `mankai-id`;
  - `version.rb` 0.1.0;
  - a LICENSE crediting Mankai contributors;
  - `.rspec`, `.changie.yaml` (with explicit `versionFormat: '## [{{.Version}}] - {{.Time.Format "2006-01-02"}}'`), `.changes/`;
  - a pinned `.rubocop.yml` from `make lint/config`;
  - a Zeitwerk `gem_loader` that ignores `errors`, `version`, `cli`, `testing` and templates;
  - `spec/integration/loading_spec.rb` calling `gem_loader.eager_load(force: true)` with zero warnings.

  Verify `gem build` succeeds.
- [ ] 1.2 Create `gems/mankai-auth-sql` in the same way, depending on `mankai-auth ~> 0.1.0`, `sequel`, and `zeitwerk`, with `spec.metadata["hanami_diagnostics"] = "lib/mankai/auth/sql/hanami_diagnostics.rb"`, Zeitwerk ignore for `hanami_diagnostics.rb`, `.changie.yaml` `2006-01-02` date format, and `spec/integration/loading_spec.rb`. Verify `gem build` succeeds.
- [ ] 1.3 Add both gems to the root `Gemfile`, plus `argon2` and `bcrypt` in the development and test group. Add `test/auth` and `test/auth-sql` to `tasks/Makefile.test`, along with lint targets and `test/all`. Add `auth-sql` to `test/sql-all`, `scripts/test-matrix` and `.github/workflows/db-matrix.yml`. Register `mankai-auth` and `mankai-auth-sql` in `tools/principles/checks/docs_and_repo_checks.rb` (`CORE_PLUGGABLE_GEMS`, `RUBOCOP_PACKAGES`, `EVENT_FILES`) and `tools/principles/rubocop/rules.yml`. Verify `make test/auth` and `make test/auth-sql` run empty suites.
- [ ] 1.4 Add both gems to `test.yml`, `lint.yml` and the gem build job. Verify `make lint/all` passes (including `Mankai/*` RuboCop cops and `scripts/principles-check.rb`).
- [ ] 1.5 Define `Mankai::Auth::Error < StandardError`, `ConfigurationError < Error` and `StoreError < Error` (preserving `cause`) in `errors.rb`, and the id types `acct`, `idn` and `ses`. Verify a spec asserts the `IdType#length` values 31, 30 and 30 and that every class/module/method/constant carries YARD `@api` and `@since 0.1.0`.

## 2. Values and store interface

- [ ] 2.1 Implement the frozen `Data.define` values `Account`, `Session`, `Principal`, `Identity`, `Delivery`, `Registration`, `Client` (`Client.from_rack`), `AuthMethod`, and `Policy`, with their predicates, defensive `dup.freeze` on caller collections, and secret redaction in `#inspect` on components holding secrets. `Session` also needs `revoked_at`, `revoke_reason` and `active?(now)`. `Delivery` also needs `token_purpose`, following the kind table in design.md. Verify specs for `locked?`, `confirmed?`, `disabled?`, `active?`, `recently_authenticated?` and every `token_purpose`.
- [ ] 2.2 Write both the shared RSpec store examples (`lib/mankai/auth/testing/store_examples.rb`) and the Minitest store contract module (`lib/mankai/auth/testing/store_contract.rb`), covering every scenario in `specs/auth/store-interface`. These include the concurrent counter (8 threads), compare-and-set writes returning `Failure(:conflict)` under a race, `find_session` returning revoked rows, the last-method guard, revoking without deleting (revoked rows unchanged on a second revoke), `delete_ended_sessions` leaving active rows alone, cascading delete, `StoreError` wrapping unexpected adapter failures with `cause`, and nested transactions.
- [ ] 2.3 Implement `Stores::Memory`: mutex/copy-on-write transactions that never hold a global monitor across user notifier callbacks, normalized-email uniqueness, and fork-safe reset after `Process.fork`. Verify it passes both the RSpec shared examples and the Minitest store contract, plus a `Process.fork` regression spec.

## 3. Crypto primitives

- [ ] 3.1 Implement the hasher facade, with `:argon2id` (m=19456, t=2, p=1), `:bcrypt` (cost 12, rejects more than 72 bytes), legacy hashers and `needs_rehash?`. The main hasher hashes the NFKC-normalized password, HMAC'd with `pepper` when set. Legacy hashers verify the raw input with `legacy_pepper` appended, which is Devise's scheme. Compute the dummy hash once, outside any lock (storing under an instance mutex). Require each hasher gem in `prepare` with an exact `LoadError#path` guard, and raise `ConfigurationError` naming the Gemfile line when it's missing. Parse stored hash parameters and refuse those out of bounds (Argon2 memory over 1 GiB, iterations over 10, parallelism over 16; bcrypt cost over 16) with `mankai.auth.hash_out_of_bounds`. Redact `pepper`/`legacy_pepper` in `#inspect`. Verify the specs in `specs/auth/passwords`, including a real bcrypt hash generated by Devise with a pepper as a fixture, and a hostile hash that's refused without allocating memory.
- [ ] 3.2 Implement the password policy: NFKC length 15 to 128, the email similarity rule (local part of 4 or more characters, Levenshtein distance 3 or less) and the breached-password rejection returning `Failure([:invalid_input, {password: [...]}])`. Verify the scenarios in `specs/auth/passwords`.
- [ ] 3.3 Implement the breach checks: `:hibp` (SHA-1 range API, 5-character prefix, `Add-Padding`, `net/http` executed outside the LRU mutex, 2 s timeout, 1 MiB response-body cap and bounded `Zlib::Inflate` if compressed, `max_breaches`, fails open with an event and structured warning, `breach_check_fail_closed`), container-key checks (`#call(password)` returning boolean) and `:none`. Cache range responses per prefix for 1 h using `Process.clock_gettime(Process::CLOCK_MONOTONIC)` (injectable for sleep-free unit tests; mutex-guarded LRU of 10,000 entries, or `breach_check_cache_key`). Verify with a stubbed HTTP server that only the prefix is sent, that network errors fail open, that oversized responses are rejected safely, and that two passwords with the same prefix make one request.
- [ ] 3.4 Implement the key ring: HKDF-SHA256 per purpose and for the fingerprint key, sign with key 0, verify with all keys, redacting `secret_keys` in `#inspect`. Verify the cross-purpose and rotation scenarios in `specs/auth/tokens`.
- [ ] 3.5 Implement `Tokens`: the `v1.<payload>.<mac>` format (rejecting tokens > 2,048 bytes before decoding), the purposes and lifetimes, state fingerprints as described in design.md (including `email` for reset, invitation and email change), constant-time `Rack::Utils.secure_compare` for both MAC and fingerprint checks, `issue` loading state from the store, and `verify` returning `:invalid`, `:expired` or `:stale` without ever raising. Add a helper for consuming operations that re-checks the state and writes with compare-and-set. Verify every scenario in `specs/auth/tokens`, plus fuzzed garbage input.

## 4. Rate limiting and redirects

- [ ] 4.1 Implement the limiter contract, `call(bucket, key, limit:, period:, cost: 1)` returning `Success(remaining)` or `Failure([:rate_limited, retry_after])`, where `cost: 0` only checks. Add `RateLimiters::Memory.new(monotonic_clock: ...)` (mutex, `CLOCK_MONOTONIC` windows, drops expired windows, fork-safe), `RateLimiters::Cache.factory(cache_key:)` (resolved from the container at first use) and `RateLimiters::Cache.new(cache:)`. Add the 14-bucket table from design.md with `rate_limits` overrides, hashed keys, and fail-open with an event or fail-closed with `rate_limiter_fail_closed` (`Failure([:rate_limited, nil])`). Verify the scenarios in `specs/auth/rate-limiting` (with zero `sleep` in unit specs), including 10 threads against a limit of 5, checks with `cost: 0`, post-`fork` safety, and a mankai-cache memory store.
- [ ] 4.2 Implement `ReturnTo`: single leading slash, no backslash or control characters, still a single leading slash after percent-decoding and resolving dot segments, `allowed_return_urls` segment matching, and the `default_return_to` fallback. Register it as `auth.return_to`. Verify the scenarios in `specs/auth/redirects`, plus a table of known open-redirect payloads.

## 5. Provider

- [ ] 5.1 Implement `ProviderSource`:
  - every setting and default in design.md's settings table, including `clock`;
  - `prepare`: all validation (required settings, types, numeric bounds, feature names, the notifier requirement, bucket names, `cookie_secure`, `unlock_strategy`), requiring the hasher gems with exact `LoadError#path` guards, and registering every `mankai.auth.*` event up front on the notifications bus;
  - `start`: builds and registers only the components of enabled features, spawning 0 threads (`Thread.list.size` unchanged), running 0 DB/network calls, and remaining retry-safe if a factory fails;
  - `stop`: idempotent, releasing only provider-owned resources (never closing/disconnecting shared stores or DB pools);
  - structured `:none` warnings via `logger.tagged("mankai-auth")` (stdlib fallback, never `Kernel#warn`).

  Verify every scenario in `specs/auth/provider`, including that start runs against an unreachable database, `Thread.list.size` is unchanged, retry-safe start, shared-store slice `stop`, and `HANAMI_SLICES` partial loading.
- [ ] 5.2 Implement the instrumenter: thread-safe `Instrumenter#register`, zero-cost `Instrumenter::NULL` without `notifications`, `CLOCK_MONOTONIC` durations, and a payload allow-list. Verify two specs. One walks every event in design.md's event table and asserts its publishers, trigger and payload fields. The other asserts that no email, IP, user agent, token or password appears in any payload or structured log (`specs/auth/events`).
- [ ] 5.3 Implement notifier resolution on each call, raising `ConfigurationError` when the key is missing, and skipping when the notifier is optional. Add mutex-guarded `Testing::RecordingNotifier` (`deliveries` returning a `.dup`). Verify the scenarios in `specs/auth/notifications`.

## 6. Authentication and sessions

- [ ] 6.1 Implement `Authenticate`:
  - input schema (checking `hash.key?` for optional fields, returning `Failure([:invalid_input, errors])`) and rate limits (`Failure([:rate_limited, retry_after])`);
  - dummy-hash timing for unknown, passwordless, locked and disabled accounts;
  - `:locked` and `:disabled` without verifying the password;
  - the confirmation grace period;
  - rehashing;
  - lockout counting and locking with deliveries;
  - events.

  Verify every scenario in `specs/auth/authentication` and `specs/auth/lockout`. The timing spec should count hash verifications, not measure the clock.
- [ ] 6.2 Implement `auth.session`:
  - `sign_in(request, response, …)` (with injectable `random:` for deterministic token-digest collision testing): token, digest row, `AuthMethod` list, renewing the session ID, `clear_session_keys`, revoking the browser's previous session with reason `replaced`, returning `Success(Session)`;
  - `sign_in` with `remember: true` raises `ConfigurationError` when `:remember` is off; `sign_in` and `sign_out` update the per-request cache;
  - `sign_out` (revoke returning `Success()`, plus `Clear-Site-Data` over HTTPS unless `clear_site_data` is false), `sign_out_everywhere` (returning `Success(count)`, no recent sign-in), `list` (active only), `history` (all, newest first), and `revoke` (via `find_session`, scoped to the account, returning `Success()`, no recent sign-in);
  - `reauthenticate`: appends an `AuthMethod`, uses the `reauthenticate_account` bucket, counts failures toward lockout, and returns `Success(Principal)`, `Failure(:invalid_credentials)`, `Failure(:locked)`, `Failure(:disabled)`, or `Failure([:rate_limited, retry_after])`;
  - every end of a session sets `revoked_at` and `revoke_reason` and keeps the row;
  - the insecure-cookie structured warning once per `Session` instance (mutex-guarded ivar, never class state);
  - Rack-agnostic `ConfigurationError` when there's no Rack session (mentioning Rack session middleware and Hanami's `config.actions.sessions`).

  Verify the `specs/auth/sessions` scenarios with `Rack::MockRequest` and `Rack::Session::Cookie`.
- [ ] 6.3 Implement `auth.current.call(request, response = nil)`: token lookup, the revoked, expired, disabled and locked checks (revoking with the matching reason), the idle timeout (`remember_idle_timeout` for remembered sessions), the throttled touch, optional extension (`extend_sessions`, when `now - (expires_at - lifetime) >= extend_after`, capped at `created_at` plus `max_session_age`, refreshing the remember cookie on `response` when provided), and per-request caching in `request.env`. Verify the scenarios in `specs/auth/sessions`, including a single store query per request and both `(request, response)` and read-only `(request)` call paths.
- [ ] 6.4 Implement `auth.remember` and session restore (`restore(request, response = nil)`). Restoring accepts only active, remembered sessions, renews the Rack session ID, and keeps `authenticated_at`. Set the cookie attributes (`HttpOnly`, `SameSite=Lax`, `Secure` on HTTPS or with `cookie_secure`, `remember_cookie_domain` and `remember_cookie_path`), and clear invalid cookies on `response` when provided. Verify the scenarios in `specs/auth/remember-me`.
- [ ] 6.5 Implement `auth.http_basic` (header byte-length cap, strict Base64 + UTF-8/colon/control-char handling, its own failure-only buckets checked with `cost: 0`, plus lockout counting), and `auth.cleanup` with a required `older_than` that deletes only sessions that ended before the cutoff. Verify their scenarios, including malformed Basic headers and that active and recently ended sessions survive.

## 7. Account flows

- [ ] 7.1 Implement `SignUp`, in the order of checks in `specs/auth/accounts`:
  - the `sign_up_ip` and `sign_up_email` limits (`Failure([:rate_limited, retry_after])`);
  - validation (`Failure([:invalid_input, errors])`);
  - the `sign_up_guard` (`#call(email:, client:)`, resolved on each call, returning `Failure([:sign_up_denied, reason])`);
  - the policy, and hashing before the existence check, so timing is equal;
  - enumeration-safe `Registration` when confirmation is on, `:email_taken` when it's off;
  - the `:confirmation` delivery inside the transaction.

  Verify the scenarios in `specs/auth/accounts`, including one hash for taken and new emails.
- [ ] 7.2 Implement `RequestReset` (identical outcomes, `notify_unknown_recipients`) and `ResetPassword` (`purpose:` `:reset_password` or `:invitation`). A reset revokes all sessions, clears the lock, sets `confirmed_at` if unset, sends `:password_changed`, returns `:disabled` for disabled accounts, and consumes the token atomically. Verify the scenarios in `specs/auth/recovery`, including the concurrent double submit.
- [ ] 7.3 Implement `Confirm` (both purposes, atomic), `ResendConfirmation` (`confirmation_ip` and `confirmation_email`), and `ChangeEmail`:
  - recent sign-in and the `change_email_account` limit;
  - same address returns `Failure([:invalid_input, {new_email: [...]}])`;
  - a taken address returns the same `Success` with confirmation on, plus `:already_registered`;
  - otherwise the change runs with or without confirmation, with the email-change deliveries.

  Verify the scenarios in `specs/auth/confirmation` and `specs/auth/accounts`.
- [ ] 7.4 Implement `ChangePassword` (recent sign-in, keep the current session, `:password_changed`), `DeleteAccount`, `RequestUnlock` (`unlock_ip` and `unlock_email`) and `Unlock` (atomic). Verify their scenarios, including a reset clearing an attacker's lock.
- [ ] 7.5 Implement the `auth.admin.*` operations:
  - `issue_recovery_token`: the token never appears in events or logs;
  - `import_account`: `:email_taken`, and `:unsupported_hash` unless the hash is recognized within bounds;
  - `unlock`: clears any lock, whatever the strategy;
  - invitations, `force_reset` and `issue_recovery_token` raise `ConfigurationError` when `:recovery` is off. Disable, force-reset and revoke revoke sessions rather than delete them. Verify the scenarios in `specs/auth/administration`, including a Devise bcrypt import with `legacy_pepper` that then signs in.
- [ ] 7.6 Write an end-to-end spec using only the memory store, plain Rack and no Hanami: sign up, confirm, sign in, remember, change password, reset, lock, unlock and delete. Verify it passes with Hanami constants undefined.

## 8. SQL store

- [ ] 8.1 Write the migration template for the four prefixed tables, with the columns (including `revoked_at`, `revoke_reason` and the JSON `methods` text), indexes (including `sessions (account_id, revoked_at)` and `sessions.revoked_at`) and foreign keys in design.md, `create_table?`, a children-first `down`, an editable-migration header comment, and `datetime(6)` on MySQL. Validate `table_prefix` against `/\A[a-z_][a-z0-9_]*\z/` and `migration_dsl` against `%w[ROM::SQL Sequel]`. Implement `Migration.render`, `.install` (file named `create_<table_prefix>tables`) and `.apply` (building `Sequel.migration` directly in Ruby, never `eval`), modeled on `mankai-cache-sql`. Verify the scenarios in `specs/auth-sql/migration` on SQLite.
- [ ] 8.2 Implement `Mankai::Auth::SQL.store` and direct `Mankai::Auth::SQL::Store.new(db:, table_prefix:)`:
  - gateway forms, resolved lazily, and `table_prefix` validated against `/\A[a-z_][a-z0-9_]*\z/` (unknown kwargs raise `ArgumentError` at call site; invalid values raise `ConfigurationError` at `prepare`/`start`);
  - bound parameters only and zero `Sequel.lit`;
  - the atomic `UPDATE`-then-read counter;
  - compare-and-set writes as conditional `UPDATE … WHERE`, returning `Failure(:conflict)` when no row matched;
  - unique violations mapped to `Failure` (and a deterministic retry on a token-digest collision);
  - unexpected DB exceptions wrapped in `Mankai::Auth::StoreError` preserving `cause`;
  - explicit child deletes;
  - SQLite `busy_handler_timeout` advisory warning once per store instance;
  - joining outer transactions and fork-safe operation.

  Verify it passes both the RSpec shared store examples and the Minitest store contract on SQLite, plus a `Process.fork` spec.
- [ ] 8.3 Implement `Mankai::Auth::SQL::Diagnostics::MissingTables` and `lib/mankai/auth/sql/hanami_diagnostics.rb` (matching `*_accounts`, `*_passwords`, `*_identities`, `*_sessions` across SQLite/PG/MySQL/MariaDB), with unit spec `spec/unit/mankai/auth/sql/diagnostics_spec.rb`. Register `CLI.installers[:sql]` when the CLI is loaded (with exact `LoadError#path` guard). Verify `make test/auth-sql` and the database matrix (`make db/up && make test/matrix`) pass on PostgreSQL, MySQL and MariaDB, including the 8-connection counter and the racing sign-up.
- [ ] 8.4 Write the app-transaction spec: an app transaction wraps sign-up and a failing insert into an app table, and no account remains (`specs/auth-sql/store`).

## 9. Installer and test helpers

- [ ] 9.1 Implement `hanami auth install` (`--slice`, `--backend`, `--skip-views`), validating `--slice NAME` against `/\A[a-z_][a-z0-9_]*\z/`. It skips existing files and prints the routes, the setting with `constrained(min_size: 32)` (and slice-prefixed env var note for `--slice`), the provider and the hasher gem. With `--slice NAME`, it uses `mankai.auth.NAME`, `NAME_auth_remember` and the `NAME_auth_` table prefix. Verify the scenarios in `specs/auth/installer` with a temporary app directory.
- [ ] 9.2 Write the generated templates:
  - thin actions (calling `auth.current.call(request, response)`), with POST or DELETE for every state change;
  - GET-renders-a-page for emailed links;
  - generic failure messages;
  - `app/operations/auth/sign_up.rb` (`Dry::Operation`) wrapping `auth.sign_up` and user creation in one transaction so the sign-up action stays thin;
  - the `Auth::Authentication` module (with `# auto_register: false`), with `require_account` storing `return_to` through `auth.return_to` and `current_principal` calling `auth.current.call(request, response)`;
  - an `Auth::Deliver` notifier that enqueues a job with `kind`, `account_id` and `email` when mankai-jobs is present (exact `LoadError#path` guard). The job sends to `email` and issues a token only for `Delivery#token_purpose`. Also a mailer and a locale file.

  Verify by generating into the demo app and running its request specs (task 10.1).
- [ ] 9.3 Implement `Testing::FastHasher` (test environment only, using `Rack::Utils.secure_compare` and accepting optional `env:` override for testing), `FakeClock` (passed through `clock`), `Testing::Middleware` (test environment only, accepting optional `env:`, reads `X-Mankai-Auth-Test-Token`), `Testing.sign_in` (creates a session row and sets that header on the rack-test session), and Minitest helpers alongside RSpec helpers. Verify the scenarios in `specs/auth/testing`.

## 10. Demo app and docs

- [ ] 10.1 Wire the demo app:
  - the `auth_secret` setting and the provider (SQL store, cache limiter, `breach_check: :none` in tests only);
  - run the installer, then the migrations;
  - a users table linked by `account_id` and a `Dry::Operation` wrapping sign-up + user insert;
  - a thin mankai-jobs notifier job delegating to an operation.

  Add request specs for sign-up, confirm, sign-in, reset, lockout and the open-redirect fallback. Verify `make test/demo` passes.
- [ ] 10.2 Write the docs:
  - both gem READMEs as reference pages, under `docs/reference/auth` and `docs/reference/auth-sql`, documenting every setting/default, every `mankai.auth.*` event 1:1, and standalone non-Hanami usage;
  - a tutorial: add sign-in to an app;
  - guides: confirmation, recovery, lockout (including the denial-of-service trade-off and the settings that soften it), rate limiting, sessions and devices (including retention cleanup), migrating from Devise (`import_account`, `legacy_pepper`), testing (the test middleware, RSpec and Minitest), and authenticating mankai-sockets connections with `auth.current`;
  - the explanation page "How mankai-auth works", covering sessions, tokens and why there's no JWT;
  - the compatibility table, `zensical.toml` nav and the security notes in `SECURITY.md`.

  Verify `make docs/build` passes in strict mode.
- [ ] 10.3 Add changelog fragments with `make changie/new GEM_NAME=mankai-auth` and `GEM_NAME=mankai-auth-sql`, and update AGENTS.md (nine gems, the new make targets). Verify `make all` passes.

## 11. Integration check

- [ ] 11.1 Walk the review checklist in PRINCIPLES.md against the finished gems, and the security properties checklist in design.md against the behavior. Record any deviation in design.md. Verify `openspec validate add-mankai-auth --strict`, `make lint/all`, and `make all` pass.

## Workflow follow-up

- Get an external security review before 1.0.
- Register the `mankai-auth` and `mankai-auth-sql` trusted publishers shortly before the first release. Release mankai-auth before mankai-auth-sql.
- Follow-up OpenSpec changes, listed under Future Changes in design.md:
  - `add-mankai-auth-passwordless`: email codes and sign-in links, identifier-first sign-in, passkeys;
  - `add-mankai-auth-mfa`: TOTP, recovery codes, step-up;
  - `add-mankai-auth-oidc`: OIDC and OAuth2 sign-in, account linking;
  - `add-mankai-auth-migration`: legacy hash formats, lazy migration;
  - `add-mankai-auth-tokens`: API tokens, JSON flows, cross-request caching;
  - `add-mankai-auth-identifiers`: usernames, phone numbers, several emails;
  - the smaller additions: `hanami auth calibrate`, and a Have I Been Pwned check at sign-in;
  - separate gems: an OAuth and OIDC provider; SAML, organizations and B2B single sign-on.
- Archive this change after review, from its own worktree, then `wt merge`.
