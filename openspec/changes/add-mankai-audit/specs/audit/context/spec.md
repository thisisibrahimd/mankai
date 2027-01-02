# Spec Delta

## Purpose

Lets an app set the acting user, tenant and request details once per request or job, so every event recorded during that unit of work carries them, without globals: the context lives in an injected component and is filled by Rack middleware or by app code.

## ADDED Requirements

### Requirement: Context value
`Mankai::Audit::Context` SHALL be a `Data` value with members `actor` (an `Actor` or nil), `tenant_id`, `request_id`, `ip_address` and `user_agent` (each a String or nil), all defaulting to nil. `Context::EMPTY` SHALL be the context with every member nil.

#### Scenario: Copy with a new actor
- **WHEN** `ctx.with(actor: Mankai::Audit::Actor.new(type: "User", id: "1"))` is called
- **THEN** a new Context is returned and `ctx` is unchanged

### Requirement: Context scope component
`Mankai::Audit::ContextScope` SHALL keep a current context per fiber. `#with(context_or_hash) { ... }` SHALL require a `Context` or `Hash` and a block (raising `ArgumentError` otherwise), make the context current for the block and restore the previous one afterwards, also when the block raises; a Hash SHALL be converted with `Context.new`, its `actor` with the actor rules of audit/recording.

#### Scenario: Restored after the block
- **WHEN** code calls `scope.with(tenant_id: "acme") { }` while no context is set
- **THEN** inside the block `scope.current.tenant_id` is `"acme"`, and afterwards `scope.current` equals `Context::EMPTY`

#### Scenario: Restored after an exception
- **WHEN** the block raises
- **THEN** the previous context is current again before the exception propagates

### Requirement: Current context
`ContextScope#current` SHALL return `Context::EMPTY` when no `with` block is active, and never nil.

#### Scenario: Nothing set
- **WHEN** no `with` block is active
- **THEN** `scope.current.actor` is nil

### Requirement: Updating the current context
`ContextScope#update(**attrs)` SHALL replace the current context with `current.with(**attrs)` for the rest of the innermost active `with` block, converting `actor:` with the actor rules. Outside any `with` block it SHALL raise `ConfigurationError` with message `update needs an active context; wrap the work in ContextScope#with`.

#### Scenario: Setting the actor after authentication
- **WHEN** middleware opened a context and an action later calls `update(actor: {type: "User", id: "5"})`
- **THEN** events recorded later in that request have `actor_id` `"5"`

#### Scenario: Update outside a scope
- **WHEN** `update(tenant_id: "x")` is called with no active `with` block
- **THEN** `Mankai::Audit::ConfigurationError` is raised

### Requirement: Isolation between scopes, threads and fibers
Each `ContextScope` instance SHALL store its state inside a single fixed `Fiber[:mankai_audit_contexts]` Hash keyed by the scope instance (no dynamic Symbols), so two instances never see each other's context. Concurrent threads and fibers SHALL not see each other's context, and a thread or fiber started inside a `with` block SHALL start with the context current at its creation.

#### Scenario: Two concurrent requests
- **WHEN** two threads each open a context with a different actor and record events through one recorder
- **THEN** each event carries the actor of the thread that recorded it

#### Scenario: Child thread inherits
- **WHEN** code inside a context with tenant `"acme"` starts a `Thread` that records an event
- **THEN** that event's `tenant_id` is `"acme"`

#### Scenario: Separate scopes
- **WHEN** scope A has an active context with tenant `"a"` and scope B has none
- **THEN** `B.current` equals `Context::EMPTY`

### Requirement: Rack middleware
`Mankai::Audit::Middleware.new(app, scope:, actor: nil, tenant: nil)` SHALL run each request inside `scope.with`, filling `request_id` (`X-Request-Id`), `ip_address` (`Rack::Request#ip`) and `user_agent` (`User-Agent`), sanitized as design.md says, and `actor`/`tenant_id` from the optional callables, each called with the Rack env. The middleware SHALL remain immutable after initialization and SHALL NOT reference `Hanami`.

#### Scenario: Request fields captured
- **WHEN** a request with `X-Request-Id: req-1` from IP `203.0.113.9` records an event
- **THEN** the event has `request_id` `"req-1"` and `ip_address` `"203.0.113.9"`

#### Scenario: Actor resolver
- **WHEN** the middleware has `actor: ->(env) { {type: "User", id: env["app.user_id"]} }` and `env["app.user_id"]` is 5
- **THEN** events recorded in that request have `actor_id` `"5"`

#### Scenario: Resolver error
- **WHEN** the actor callable raises
- **THEN** the error propagates and the wrapped app is not called

### Requirement: Middleware accepts a scope or lazy callable
`scope:` SHALL accept a `Mankai::Audit::ContextScope` or a zero-argument callable returning one (evaluated on each request, never cached, so container reloads stay fresh). Passing anything else, or a callable that does not return a `ContextScope`, SHALL raise `ConfigurationError` with message `scope must be a Mankai::Audit::ContextScope or a callable returning one`.

#### Scenario: Lazy scope callable in a Hanami app
- **WHEN** the middleware is added with `scope: -> { Hanami.app["audit.context"] }`
- **THEN** each request resolves and uses the current `"audit.context"` component

#### Scenario: Invalid scope
- **WHEN** `Mankai::Audit::Middleware.new(app, scope: nil)` is called or a callable returns a non-scope object
- **THEN** `Mankai::Audit::ConfigurationError` is raised

### Requirement: Client headers cannot break recording
Values taken from the request SHALL never make recording fail: invalid bytes are replaced, an over-long request id is dropped, the user agent is cut to 1024 characters, and an unparsable IP address becomes nil.

#### Scenario: Hostile headers
- **WHEN** a request sends a 300-character `X-Request-Id` and a `User-Agent` with invalid UTF-8 bytes, and the action records an event
- **THEN** the event is stored with `request_id` nil and a valid UTF-8 `user_agent`
- **AND WHEN** a request arrives behind a trusted proxy with `X-Forwarded-For: 1.2.3.4/8` and records an event
- **THEN** that event's `ip_address` is nil and recording succeeds

