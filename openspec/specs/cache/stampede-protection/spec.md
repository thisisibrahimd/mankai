# cache/stampede-protection Specification

## Purpose

Prevents many callers from recomputing an expired popular entry at once by letting one recompute
while others keep reading the old value.

## Requirements

### Requirement: Race condition TTL
When `fetch` with `race_condition_ttl:` finds an expired entry, the first caller SHALL write the
old value back for `race_condition_ttl` seconds and then recompute. Other callers SHALL get the old
value until the new one is stored.

#### Scenario: A popular entry expires
- **WHEN** an entry fetched with `race_condition_ttl: 10` expires, and two callers fetch it
- **THEN** the first recomputes, and the second gets the old value

### Requirement: No protection without the option
Without `race_condition_ttl:`, every caller that misses SHALL run the block.

#### Scenario: Two misses
- **WHEN** two callers fetch an expired entry without the option
- **THEN** both run the block
