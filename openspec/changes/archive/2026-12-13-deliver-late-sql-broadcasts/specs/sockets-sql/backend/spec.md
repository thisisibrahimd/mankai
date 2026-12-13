# Spec Delta

## MODIFIED Requirements

### Requirement: Backend options
`Mankai::Sockets::SQL.backend` SHALL accept `gateway` (`"db.gateway"`), `table`
(`:sockets_messages`), `polling_interval` (0.1), `batch_size` (500), `retention` (86,400),
`trim_every` (100), `trim_batch_size` (200), `trim` (`:thread`), `silence_polling` (`true`) and
`late_commit_window` (5). Numbers SHALL be greater than zero.

#### Scenario: An invalid option
- **WHEN** `polling_interval` is 0
- **THEN** the provider raises `Mankai::Sockets::ConfigurationError` when it starts

#### Scenario: An invalid late commit window
- **WHEN** `late_commit_window` is 0
- **THEN** the provider raises `Mankai::Sockets::ConfigurationError` when it starts

## ADDED Requirements

### Requirement: Late commits
The listener SHALL deliver a row on a watched stream when its transaction commits within
`late_commit_window` seconds of inserting it, even when rows with higher ids were delivered first.
It SHALL deliver each row at most once.

#### Scenario: Two transactions committing out of order
- **WHEN** transaction A publishes to `chat:1` and gets the lower id, transaction B publishes to
  `chat:1` and commits, and A commits one second later
- **THEN** subscribers to `chat:1` receive B's message, then A's message, each once

#### Scenario: A transaction open longer than the window
- **WHEN** a transaction publishes to `chat:1` and commits 10 seconds later, with
  `late_commit_window` of 5, after rows with higher ids were delivered
- **THEN** subscribers might not receive its message

#### Scenario: A row polled again
- **WHEN** the listener reads a row it already delivered while re-reading the window
- **THEN** it doesn't deliver the row again
