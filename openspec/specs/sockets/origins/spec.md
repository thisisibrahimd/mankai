# sockets/origins Specification

## Purpose

Protects WebSocket endpoints from cross-site connections by checking the `Origin` header against an
explicit allow list.

## Requirements

### Requirement: Required allow list
`allowed_origins` SHALL be `:same_origin` or an `Array` of exact origins and subdomain wildcards,
parsed at boot. There SHALL be no "allow all" value.

#### Scenario: An invalid pattern
- **WHEN** `allowed_origins` contains `"not a url"`
- **THEN** the provider fails at boot

### Requirement: Matching
An exact origin SHALL match scheme, host and port, with a missing port meaning the scheme's
default. A wildcard SHALL match subdomains only.

#### Scenario: A wildcard and the bare domain
- **WHEN** `allowed_origins` is `["https://*.example.com"]` and a page on `https://example.com`
  connects
- **THEN** the request is refused

### Requirement: Refusal
A request without an `Origin` header, or with a disallowed one, SHALL get HTTP 403 before the
upgrade and a `mankai.sockets.reject` event with `origin` and `reason: :origin`.

#### Scenario: A missing Origin
- **WHEN** a client connects without an `Origin` header
- **THEN** the response is 403
