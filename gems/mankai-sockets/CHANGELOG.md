# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Break Versioning](https://www.taoensso.com/break-versioning).

## [0.1.0]

### Added

- A websocket Rack endpoint, validated typed frames, channels with declared params and actions, cookie or token authentication, and a strict origin policy.
- A reactor/executor transport with a serial mailbox per session, a hub for stream fan-out, size and connection limits, and connection revocation by identity.
- A dry-system provider source registering `sockets.endpoint`, `sockets.server`, `sockets.broadcaster`, `sockets.backend`, `sockets.channels` and optional `sockets.tokens`.
- An in-process memory backend, shared backend examples, test helpers, events, and a `hanami sockets install` command.
- A dependency-free browser client with explicit connect, subscriptions, actions, heartbeats and injectable reconnect policy.
- `Mankai::Sockets::Testing::Matchers` adds `have_broadcast` and `assert_broadcast` as instance methods; `have_broadcast` accepts composable matchers such as `a_hash_including`, and `assert_broadcast` raises `Minitest::Assertion` when Minitest is loaded.

### Fixed

- The `mankai.sockets.action` event is now emitted for every action, with `session_id`, `channel`, `subscription_id`, `action` and `outcome` (`:success`, `:failure` or `:error`).
- `Tokens#issue` accepts non-String subjects such as Integer ids and stores them as Strings, so `issue(current_user.id)` works; the authenticator always receives a String subject.
- The provider starts when a channel injects one of its own components, such as an operation that uses `sockets.broadcaster`; a channel that fails to load now reports the error instead of "is not registered".
- Slice-prefixed channel keys such as `"admin:channels.reports"` resolve from a provider registered in the app.
- `hanami sockets install` prints a provider that works as written (`allowed_origins = :same_origin`, a session authenticator, the SQL backend line for `--backend=sql`), and copies the client to `public/js` when hanami-assets is not bundled.
- The browser client calls `disconnected()` only for subscriptions the server accepted, resets its reconnect backoff after a successful connection, and no longer reconnects after close code 4429.
- The memory backend calls listeners outside its lock, so a broadcast can no longer deadlock with a subscription being added at the same time.
- With `allow_anonymous = true` and no authenticator, clients connect with anonymous identities instead of being closed with 4401.
