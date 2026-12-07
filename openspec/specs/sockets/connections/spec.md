# sockets/connections Specification

## Purpose

Defines the per-connection and per-identity limits the server enforces, and how an app disconnects
an identity across processes.

## Requirements

### Requirement: Frame, subscription and buffer limits
Inbound frames above `max_frame_size` SHALL close with 1009, a subscription past
`max_subscriptions` with 4429, and unsent data above `max_buffered_bytes` with 4008.

#### Scenario: A slow consumer
- **WHEN** a client stops reading and its unsent data passes 1 MiB
- **THEN** the server closes it with code 4008

### Requirement: Connections per identity
A process SHALL accept at most `max_connections_per_identity` connections per identity key, and
close one more with 4430. The limit SHALL apply per process.

#### Scenario: A 21st tab
- **WHEN** a user with 20 connections in one process opens another
- **THEN** it closes with code 4430

### Requirement: Disconnecting an identity
`server.disconnect(identity_key)` SHALL publish a control message through the backend. Each process
that receives it SHALL close that identity's connections with 4401. It SHALL work from processes
that serve no connections.

#### Scenario: Signing a user out
- **WHEN** a job calls `disconnect("user:42")` with the SQL backend
- **THEN** every process closes user 42's connections with 4401
