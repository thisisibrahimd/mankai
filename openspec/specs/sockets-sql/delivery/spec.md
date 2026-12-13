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

### Requirement: Delivery order
Messages on a stream SHALL be delivered in the order the listener finds their committed rows, which
can differ from id order when transactions commit out of order. The `stream_id` of a later message
can therefore be lower than one already received.

#### Scenario: A late commit
- **WHEN** a message with id 10 commits after a message with id 11 on the same stream was delivered
- **THEN** subscribers receive the message with `stream_id` 11 before the one with `stream_id` 10
