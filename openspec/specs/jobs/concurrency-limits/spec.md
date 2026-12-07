# jobs/concurrency-limits Specification

## Purpose

Caps how many jobs that share a key can run at the same time, for backends that can enforce it.

## Requirements

### Requirement: Declaring a limit
`concurrency` SHALL accept `limit` (required), `key` (`nil`, an argument name, or a lambda of the
arguments), `duration` (default 900 seconds) and `on_conflict` (`:block` or `:discard`). Unknown
keys SHALL raise a configuration error.

#### Scenario: A missing limit
- **WHEN** a job sets `config.concurrency = {key: :account_id}`
- **THEN** a configuration error says that `:limit` is required

### Requirement: Keys include the job key
The effective concurrency key SHALL always include the job key, so different jobs never share
slots by accident.

#### Scenario: Two jobs with the same argument
- **WHEN** two different jobs each set `{limit: 1, key: :account_id}`, and both run for account 7
- **THEN** each job has its own slot

### Requirement: Conflict behaviour
With `:block`, a job without a free slot SHALL wait until one frees up. With `:discard`, it SHALL be
dropped and recorded as discarded.

#### Scenario: Discarding on conflict
- **WHEN** a job with `{limit: 1, on_conflict: :discard}` is ready while another holds the slot
- **THEN** it is discarded

### Requirement: Slot duration as a safety net
A slot SHALL be freed after `duration` seconds even if its release is lost. A job that runs longer
MAY overlap with the next one.

#### Scenario: A lost release
- **WHEN** a worker dies while holding a slot
- **THEN** the slot is freed no later than `duration` seconds after it was taken

### Requirement: Backend support
Only backends that can enforce limits SHALL apply them. The memory, inline and async backends
SHALL ignore them and run the job normally.

#### Scenario: Limits in tests
- **WHEN** a job with a limit runs on the memory backend
- **THEN** it runs without waiting for a slot
