# cache/events Specification

## Purpose

Publishes cache operations on the app's notifications bus so apps can log or measure hits, misses
and timings.

## Requirements

### Requirement: Cache events
When the container has a notifications bus at `notifications_key`, the cache SHALL publish
`mankai.cache.` events `read` and `fetch` (`key:`, `hit:`), `read_multi` (`keys:`, `hits:`),
`write` and `delete` (`key:`), `write_multi` and `delete_multi` (`keys:`), `increment` (`key:`,
`amount:`), `clear` and `cleanup`.

#### Scenario: A fetch miss
- **WHEN** `fetch` misses
- **THEN** `mankai.cache.fetch` is published with `hit: false`

### Requirement: Common payload
Keys in payloads SHALL be the stored strings, after namespacing. Every event SHALL include `time:`
in milliseconds, and `exception:` when the operation raised.

#### Scenario: A decrement
- **WHEN** a caller runs `decrement("c", 2)`
- **THEN** `mankai.cache.increment` is published with `amount: -2`

### Requirement: Registration when the provider starts
The events SHALL be registered when the provider starts. Without a notifications bus, no events
SHALL be published.

#### Scenario: Subscribing in after(:start)
- **WHEN** an app subscribes to `mankai.cache.fetch` in the provider's `after(:start)`
- **THEN** the subscription succeeds
