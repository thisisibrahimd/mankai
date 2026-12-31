# Spec Delta

## Purpose

Lets workflows wait for events that match filters and correlations, combine several events with
the one, any, all and until strategies and quorum counts, and start runs when events arrive.

## ADDED Requirements

### Requirement: Waiting for one event
`wait_for_event(type:, source: nil, where: {}, timeout:)` SHALL record a subscription and return
the first matching event, or `nil` once the timeout passes. The subscription SHALL be removed when
the wait ends.

#### Scenario: Waiting for a payment
- **WHEN** a workflow calls `wait_for_event(type: "com.shop.order.paid", where: {"data.order_id"
  => 7}, timeout: 86_400)`, and the matching event is emitted
- **THEN** it returns the event, and the subscription no longer exists

### Requirement: Filters
Filters SHALL match CloudEvent attributes and JSON paths into `data`, by exact value (checking key
presence via `hash.key?` so `false`/`nil` values match accurately) or regular expression. Stored
regular expressions SHALL serialize as explicit tagged JSON objects (`{"$regex": pattern, "options":
...}`), be validated on creation, and compile with Ruby's per-regexp `timeout:` (default 50ms) to
prevent ReDoS against untrusted event payloads. Every filter entry SHALL match for the event to
match.

#### Scenario: Matching by regular expression
- **WHEN** a subscription filters `source` with `/\A\/stores\/\d+\z/`
- **THEN** an event from `/stores/12` matches, and one from `/warehouses/3` doesn't

### Requirement: Strategies
`wait_for_events` SHALL support these strategies, returning the consumed events in arrival order:
- `one:` a single filter
- `any:` the first of several filters
- `all:` one event per filter
- `any:` with `until:` keep consuming until a condition (evaluated inside determinism guards) or
  event, excluding the events consumed by `until` and bounded by configurable `max_wait_events`
- `any:` with `count:` a quorum of matching events (see `Quorum waits`)

#### Scenario: Waiting for all
- **WHEN** a workflow waits with `all: [{type: "invoice.ready"}, {type: "shipment.ready"}]`, and
  the shipment arrives first
- **THEN** it returns both events, ordered by arrival, after the invoice arrives

#### Scenario: Consuming until a stop event
- **WHEN** a workflow consumes `any: [{type: "item.added"}]` `until: {type: "cart.closed"}`, and
  three items arrive before `cart.closed`
- **THEN** it returns the three item events, and not the `cart.closed` event

### Requirement: Quorum waits
`wait_for_events` SHALL accept a positive `count:` (bounded by configurable `max_quorum_count`)
with `any:`, resolving after that many matching events have been consumed and returning them in
arrival order. `count:` SHALL be used with no other strategy and SHALL count events across all
filters. Deduplicated events SHALL NOT count twice, and the wait SHALL return `nil` on `timeout`.

#### Scenario: Two matching approvals
- **WHEN** a workflow waits with `any: [{type: "com.shop.review.approved"}], count: 2, timeout: 86_400`, and two matching approval events arrive
- **THEN** it returns both events in arrival order

#### Scenario: A duplicate event
- **WHEN** the same approval event is emitted twice with the same `source` and `id`, and one other approval arrives
- **THEN** the wait is still waiting for one more matching event

#### Scenario: A quorum that times out
- **WHEN** only one matching approval arrives before `timeout`
- **THEN** the wait returns `nil` and the subscriptions no longer exist

#### Scenario: An invalid count
- **WHEN** a workflow calls `wait_for_events` with `count: 0`, above `max_quorum_count`, or with
  `count:` and `until:`
- **THEN** the call raises `Mankai::Workflows::ConfigurationError` (faulting the run if uncaught)
  and records no subscription

### Requirement: Correlation
A subscription SHALL accept correlation keys, each a path with an optional expected value. Without
an expected value, the first matched event SHALL set it for the remaining filters of that wait.

#### Scenario: Correlating by customer
- **WHEN** a workflow waits for `all` of `invoice.ready` and `shipment.ready`, correlated on
  `data.customer_id` with no expected value, and `invoice.ready` for customer 5 arrives first
- **THEN** only a `shipment.ready` for customer 5 completes the wait

### Requirement: Correlation notifications
The engine SHALL publish pre-registered `mankai.workflows.correlation.started` when the first
correlated event of a wait is consumed, and `mankai.workflows.correlation.completed` when the wait
is satisfied (both registered up front in `ProviderSource#prepare`).

#### Scenario: Observing a correlation
- **WHEN** a correlated `all` wait receives its first and then its last event
- **THEN** `mankai.workflows.correlation.started` and then `mankai.workflows.correlation.completed`
  are published, once each

### Requirement: Pluggable matchers
Filters and correlations SHALL be evaluated by named matchers implementing the duck-typed Ruby
interface `#match?(event, filter)` and `#extract(event, path)`. The core SHALL ship `path`, and the
provider SHALL accept more by name (validated at boot). Matchers SHALL be stateless, thread-safe,
pure functions with zero SQL/network/disk I/O inside the intake transaction.

#### Scenario: A custom matcher
- **WHEN** the provider registers a matcher named `jq`, and a subscription names it
- **THEN** the intake evaluates that subscription's filter with the `jq` matcher

### Requirement: Start subscriptions
The provider SHALL accept start subscriptions that start a registered workflow type (validated
against `config.workflows` at boot) when events match. The workflow's input is the consumed events,
using the same strategies, correlation and `count:` quorum waits.

#### Scenario: Starting on an order event
- **WHEN** a start subscription starts `fulfilment` on `com.shop.order.placed`, and that event
  is emitted
- **THEN** a `fulfilment` run starts with the event in its input

#### Scenario: Starting after a quorum
- **WHEN** a start subscription declares `any: [{type: "com.shop.review.approved"}], count: 2`,
  and two matching events arrive
- **THEN** one run starts with both events in its input
