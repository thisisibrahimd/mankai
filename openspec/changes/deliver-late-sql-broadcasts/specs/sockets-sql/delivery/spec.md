# Spec Delta

## ADDED Requirements

### Requirement: Delivery order
Messages on a stream SHALL be delivered in the order the listener finds their committed rows, which
can differ from id order when transactions commit out of order. The `stream_id` of a later message
can therefore be lower than one already received.

#### Scenario: A late commit
- **WHEN** a message with id 10 commits after a message with id 11 on the same stream was delivered
- **THEN** subscribers receive the message with `stream_id` 11 before the one with `stream_id` 10
