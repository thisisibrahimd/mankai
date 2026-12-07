# sockets/provider Specification

## Purpose

Wires WebSockets into a Hanami app through a provider: the components it registers, its settings
and defaults, and boot-time validation.

## Requirements

### Requirement: Registered components
The `sockets` provider source SHALL register `endpoint`, `broadcaster`, `server`, `backend` and
`channels` under its namespace, and `tokens` only when `token_secret` is set.

#### Scenario: Mounting the endpoint
- **WHEN** routes contain `mount Hanami.app["sockets.endpoint"], at: "/sockets"`
- **THEN** WebSocket upgrades at `/sockets` reach mankai-sockets through the app's middleware

### Requirement: Provider settings and defaults
The provider SHALL accept `backend` (`:memory`), `authenticator`, `allow_anonymous` (`false`),
`allowed_origins`, `token_secret`, `channels` (`{}`), `executor_threads` (4), `logger_key`
(`"logger"`), `notifications_key` (`"notifications"`) and `clock`.

#### Scenario: Default backend
- **WHEN** an app doesn't set `backend`
- **THEN** the memory backend is used

### Requirement: Limit settings
The provider SHALL accept `max_frame_size` (65,536), `max_payload_size` (60,000),
`max_subscriptions` (100), `max_buffered_bytes` (1,048,576), `max_connections_per_identity` (20),
`hello_timeout` (10) and `heartbeat_interval` (15).

#### Scenario: A late hello
- **WHEN** a client connects and sends nothing for 10 seconds
- **THEN** the server closes it with code 4408

### Requirement: Boot-time validation
Invalid settings SHALL raise `Mankai::Sockets::ConfigurationError` when the provider starts:
missing `allowed_origins`, empty `channels`, an `authenticator` missing while `allow_anonymous` is false, a
`token_secret` under 32 bytes, an invalid origin pattern, or a channel key that isn't registered.

#### Scenario: A missing channel component
- **WHEN** `channels` maps `"chat"` to `"channels.chat"`, and no such component exists
- **THEN** the app fails to boot with `ConfigurationError`

### Requirement: Lazy runtime start
Starting the provider SHALL only build objects. Threads and backend connections SHALL start when
the process accepts its first WebSocket connection, and stop when the provider stops.

#### Scenario: A job worker
- **WHEN** a job process boots the app and only broadcasts
- **THEN** no executor or listener threads start
