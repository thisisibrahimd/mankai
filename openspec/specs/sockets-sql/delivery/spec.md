# sockets-sql/delivery Specification

## Purpose

States the SQL socket backend's delivery guarantee, so apps don't rely on it for durable events.

## Requirements

### Requirement: At-most-once delivery
Delivery SHALL be at most once. A process SHALL deliver only messages published after it began
watching a stream, SHALL never replay stored rows, and SHALL NOT retry failed deliveries.

#### Scenario: A first subscriber in a process
- **WHEN** a client subscribes to a stream no connection in its process was watching
- **THEN** it receives no earlier messages for that stream
