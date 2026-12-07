# sockets/authentication Specification

## Purpose

Defines how connections are tied to identities: the app's authenticator, anonymous connections and
signed tokens for clients that can't send the session cookie.

## Requirements

### Requirement: Authenticator
On `hello`, the server SHALL call the authenticator once on an executor thread with the upgrade
`Rack::Request` and the verified token subject or `nil`. An `Identity` SHALL accept the
connection. `nil` or an exception SHALL close it with 4401.

#### Scenario: A signed-in user
- **WHEN** the authenticator returns `Identity.new(key: "user:42", value: 42)`
- **THEN** the client receives `welcome`

#### Scenario: An authenticator that raises
- **WHEN** the authenticator raises
- **THEN** the connection closes with 4401, and `mankai.sockets.error` is published

### Requirement: Identities
`Identity.new(key:, value: nil)` SHALL require a non-empty string `key`. The `value` SHALL never be
sent to a client.

#### Scenario: An empty key
- **WHEN** code builds `Identity.new(key: "")`
- **THEN** it raises `ArgumentError`

### Requirement: Anonymous connections
With `allow_anonymous`, a connection whose authenticator returns `nil` SHALL be accepted with key
`anonymous:SESSION_ID` and value `nil`.

#### Scenario: A public feed
- **WHEN** `allow_anonymous` is true and an unauthenticated client says `hello`
- **THEN** it is accepted with its own anonymous identity

### Requirement: Tokens
With `token_secret` set, `tokens.issue(subject, expires_in: 60)` SHALL return a signed token,
raising `ArgumentError` for a `nil` or empty subject. `verify(token)` SHALL return
`Success(subject)`, `Failure(:invalid)` or `Failure(:expired)`.

#### Scenario: An expired token
- **WHEN** a client says `hello` with a token issued 61 seconds ago with the default lifetime
- **THEN** the connection closes with 4401

### Requirement: Tokens without a secret
When `token_secret` isn't set, any token in `hello` SHALL close the connection with 4401. Tokens
SHALL be checked only when the connection opens.

#### Scenario: A token the app can't verify
- **WHEN** no `token_secret` is set and a client sends a token
- **THEN** the connection closes with 4401
