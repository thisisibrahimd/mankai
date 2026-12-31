# Proposal

## Why

Hanami apps have no standard authentication library. Each app writes its own password hashing, sessions,
password resets, email confirmation and lockout, and each one tends to repeat the same security
mistakes: tokens stored in plain text, email enumeration, sessions that survive a password change,
and no rate limiting. Mankai can provide those pieces in a form that follows `PRINCIPLES.md`. That
means container components, Results, no globals, no model mixins and no routes generated from
names. Apps keep their own user tables, routes, actions and views.

## What Changes

- New gem `mankai-auth` with these parts:
  - **Accounts.** An account is separate from the ways it can sign in. The gem stores accounts and
    their credentials in its own tables and never touches app tables. The app links its own user
    record to an account ID (`acct_…`, a mankai-id prefixed ULID).
  - **Password sign-in.** Argon2id is the default hasher. A bcrypt hasher can verify passwords
    imported from Devise, and hashes are upgraded when the user next signs in. The password policy
    follows NIST SP 800-63B and rejects passwords too similar to the email. A breached-password
    check is required: the built-in Have I Been Pwned range-API check, an app component, or an
    explicit `:none`.
  - **Server-side sessions.** Each session is a database row. The Rack session holds only a random
    session token, and only its digest is stored. Sessions can be listed, revoked one at a time or
    all at once, and expire after an idle timeout or an absolute lifetime. Sensitive operations
    require a recent sign-in.
  - **Remember me.** A long-lived `HttpOnly` cookie holds the random token of a long-lived
    session row.
  - **Stateless signed tokens** for password reset, email confirmation, email change, unlock and
    invitations. Each token is bound to one purpose and expires. It also carries a fingerprint of
    the state it acts on, so it stops working once it has been used. Signing keys are derived from
    the app's secret per purpose, and keys can be rotated.
  - **Account flows.** Sign up (without revealing whether an email is registered when confirmation
    is on), email confirmation with an optional grace period, email change with reconfirmation,
    password reset, password change, temporary lockout with unlock by email or after a time, and
    account deletion.
  - **Rate limiting.** It's required: the app configures a limiter or explicitly opts out.
  - **Open-redirect protection.** Return paths after sign-in are accepted only when they're safe
    relative paths or match an allow-list.
  - **Admin operations.** Invite or create an account, disable or enable it, revoke its sessions,
    and force a password reset.
  - **HTTP Basic sign-in** for simple API and tool access.
  - **A notifier.** The app supplies a container key. The gem calls it with a `Delivery` value
    that never contains a token; the app (typically a job) issues the token and sends the email.
  - **Events.** `mankai.auth.*` events on the app's notifications bus, with no personal data and
    no secrets in their payloads.
  - **`hanami auth install`.** It generates thin actions, views, templates, a mailer, locale
    files and a base-action hook into the app, then prints the routes, settings and provider to
    add. It edits nothing.
  - **Test helpers.** A memory store, a fast hasher, a fixed clock, a rack-test sign-in helper,
    shared RSpec store examples, and a Minitest store contract module.
- New gem `mankai-auth-sql`:
  - A Sequel store for accounts, passwords, identities and sessions, on SQLite, PostgreSQL,
    MySQL and MariaDB. It uses the app's own database connection, so the app can wrap its own
    writes and the gem's writes in one transaction.
  - An idempotent migration installer and `Hanami::Diagnostics` integration for missing tables.
- The schema includes an `identities` table (provider plus subject) now, so the later OIDC and
  OAuth2 change needs no change to these tables. It may add its own table for provider tokens.

## Capabilities

### New Capabilities

- `auth/provider`: the provider source and its settings, the components it registers, boot-time
  validation, and use inside slices.
- `auth/store-interface`: the public contract every store implements, and the values it returns.
- `auth/accounts`: sign-up, email normalization and uniqueness, protection against email
  enumeration, email change, account deletion, and account status.
- `auth/passwords`: hashers, the password policy, upgrading hashes on sign-in, pepper, and the
  breached-password check.
- `auth/authentication`: checking credentials, constant-time behavior, generic failures, and HTTP
  Basic.
- `auth/sessions`: session rows, signing in and out, resolving the current principal, timeouts,
  recent sign-in, revocation, and the cookie safety warning.
- `auth/remember-me`: the long-lived remember cookie and restoring a session from it.
- `auth/tokens`: the signed token format, purposes, derived keys, key rotation, fingerprints, and
  lifetimes.
- `auth/recovery`: requesting and completing a password reset.
- `auth/confirmation`: email confirmation, the grace period, resending, and reconfirming a changed
  email.
- `auth/lockout`: counting failed attempts, temporary locks, and unlocking.
- `auth/redirects`: safe return paths and allowed return URLs, against open redirects.
- `auth/rate-limiting`: the limiter contract, the built-in limiters, and the buckets that are
  checked.
- `auth/notifications`: the notifier contract and the kinds of `Delivery`.
- `auth/administration`: operations for admins.
- `auth/events`: event names and what payloads may contain.
- `auth/installer`: the `hanami auth install` command and the rules for the code it generates.
- `auth/testing`: test helpers and shared store examples.
- `auth-sql/store`: the SQL store and its behavior on every supported database.
- `auth-sql/migration`: rendering, installing and applying the schema.

### Modified Capabilities

None.

## Impact

- New gems at `gems/mankai-auth` and `gems/mankai-auth-sql`, each with its own version, changie
  state, a pinned `.rubocop.yml`, `test/auth` and `test/auth-sql` make targets, and entries in
  CI, the database matrix and releases. AGENTS.md changes to say nine gems.
- Dependencies:
  - `mankai-auth`: dry-system, dry-monads, dry-schema, zeitwerk, mankai-id and rack. The hasher
    gems (`argon2`, `bcrypt`) aren't dependencies: apps add the one they configure.
  - `mankai-auth-sql`: mankai-auth `~> 0.1.0`, sequel, and zeitwerk.
- Optional integrations, looked up by container key only:
  - mankai-cache, for the rate limiter;
  - mankai-jobs, for the notifier in the docs and the demo app;
  - mankai-sockets, through a documented authenticator that calls `auth.current` (docs only, no
    code dependency).
- Docs: tutorial, guides, reference pages, an explanation page, and rows in the compatibility
  table.
- Demo app: sign-up, sign-in, reset and confirmation, with a mankai-jobs notifier.
- One-time release setup: two more trusted publishers on rubygems.org.
- Out of scope for this change. Each is listed under Future Changes in design.md:
  - passwordless sign-in (codes and links sent by email, passkeys);
  - MFA (TOTP, recovery codes, step-up);
  - OIDC and OAuth2 sign-in;
  - migrating hashes from other systems;
  - bearer tokens and JSON API flows;
  - usernames, phone numbers and several emails per account;
  - acting as an OAuth or OIDC provider;
  - SAML and B2B single sign-on.
