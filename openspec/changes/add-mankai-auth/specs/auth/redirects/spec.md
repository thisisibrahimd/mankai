# Spec Delta

## Purpose

Prevents open redirects after sign-in, sign-out and other flows by accepting only safe, same-site
return paths or explicitly allowed URLs.

## ADDED Requirements

### Requirement: Return-to component
The provider SHALL register `auth.return_to`, a `Mankai::Auth::ReturnTo` built from
`allowed_return_urls` and `default_return_to`. `call(value)` SHALL return `Success(path_or_url)`
or `Failure(:unsafe_return_to)`.

#### Scenario: Generated actions use the component
- **WHEN** the generated sign-in action resolves a return path
- **THEN** it calls `auth.return_to`, so the app's `allowed_return_urls` apply

### Requirement: Safe return paths
A relative value SHALL be accepted only when it starts with a single `/`, has no backslash or
control characters, and still starts with a single `/` after percent-decoding and resolving dot
segments.

#### Scenario: Protocol-relative URL
- **WHEN** the value is `//evil.example/login`
- **THEN** it returns `Failure(:unsafe_return_to)`

#### Scenario: Traversal into a protocol-relative URL
- **WHEN** the value is `/%2e%2e//evil.example`
- **THEN** it returns `Failure(:unsafe_return_to)`, because it resolves to `//evil.example`

#### Scenario: A normal path
- **WHEN** the value is `/orders/42?tab=items`
- **THEN** it returns `Success("/orders/42?tab=items")`

### Requirement: Allowed return URLs
Absolute URLs SHALL be accepted only when they match an entry in `allowed_return_urls` by scheme,
host, port and path segment prefix. An entry `/app` SHALL allow `/app/settings` but not
`/application`.

#### Scenario: Prefix without segment boundary
- **WHEN** `allowed_return_urls` is `["https://app.example/app"]` and the value is `https://app.example/application`
- **THEN** it returns `Failure(:unsafe_return_to)`

#### Scenario: No allow-list
- **WHEN** `allowed_return_urls` is empty and the value is `https://app.example/app`
- **THEN** it returns `Failure(:unsafe_return_to)`

### Requirement: Storing the return path
The generated `require_account` hook SHALL store the requested GET path under
`"#{session_key}.return_to"` only after `auth.return_to` accepts it. The generated sign-in action
SHALL redirect there once, then delete it.

#### Scenario: Returning after sign-in
- **WHEN** a signed-out user opens `/orders/42` and then signs in
- **THEN** they are redirected to `/orders/42`, and the stored path is removed

### Requirement: Unsafe values fall back
When a return value is unsafe or missing, generated actions SHALL redirect to `default_return_to`.

#### Scenario: Tampered parameter
- **WHEN** a sign-in form is submitted with `return_to=https://evil.example`
- **THEN** the user is redirected to `/`
