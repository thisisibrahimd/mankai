# sockets/testing Specification

## Purpose

Lets apps test channels without a connection, using subscription and message builders, a recording
broadcaster and broadcast matchers.

## Requirements

### Requirement: Builders
`Testing::Channels#subscription_for(params: {}, identity:, id: "s1", channel: "test")` SHALL build a
`Subscription` with a default identity keyed `"test"`, and `message(name, data = {})` SHALL build a
`Message`, also accepting keyword data.

#### Scenario: Calling a channel directly
- **WHEN** a spec calls `channel.receive(subscription_for(params: {room: 1}), message("speak",
  body: "hi"))`
- **THEN** the channel handles the action without a connection

### Requirement: Recording broadcaster
`Testing::RecordingBroadcaster` SHALL record each `[stream, data]` in `broadcasts` instead of
sending it, and return `Success` with a counter.

#### Scenario: Inspecting broadcasts
- **WHEN** a channel broadcasts through a recording broadcaster
- **THEN** `broadcasts` contains the stream and data

### Requirement: Matchers and assertions
`have_broadcast(stream, data = nil)` SHALL match a recorded broadcast, comparing `data` with `==`
or a matcher, or any data when omitted. `assert_broadcast` SHALL raise `Minitest::Assertion` when
Minitest is loaded, and `RuntimeError` otherwise.

#### Scenario: A partial match
- **WHEN** a spec expects `have_broadcast(stream, a_hash_including(body: "hi"))`
- **THEN** it passes for a broadcast with `body: "hi"` and other keys
