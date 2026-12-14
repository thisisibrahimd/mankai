# Spec Delta

## MODIFIED Requirements

### Requirement: Backend options and defaults
`Mankai::Jobs::SQL.backend` SHALL accept: `gateway` (`"db.gateway"`), `table_prefix` (`"jobs_"`),
`preserve_finished` (`true`), `in_transaction` (`:join`), `scheduler` (`true`),
`dynamic_recurring_tasks` (`false`), `recurring_reload_interval` (5), `retention` (`{}`),
`retention_interval` (600) and `wakeup` (`:auto`).

#### Scenario: Default gateway
- **WHEN** the backend is built without `gateway`
- **THEN** it uses the container's `db.gateway`

#### Scenario: An invalid wakeup value
- **WHEN** the backend is built with `wakeup: :redis`
- **THEN** building the backend raises a configuration error that lists `:auto` and `:poll`

### Requirement: Worker options
Each `workers` entry SHALL accept `queues` (`["*"]`; exact names, `prefix*` or `*`), `threads` (3),
`processes` (1), `polling_interval` (0.1) and `fallback_polling_interval` (5, or `polling_interval` when
that is longer).

#### Scenario: Two kinds of worker
- **WHEN** `workers` has an entry for `["realtime", "default"]` with 2 processes and one for
  `["low*"]`
- **THEN** `hanami jobs start` runs three worker processes

#### Scenario: A fallback interval shorter than the polling interval
- **WHEN** a `workers` entry sets `fallback_polling_interval` lower than its `polling_interval`
- **THEN** building the backend raises a configuration error

#### Scenario: A long polling interval without a fallback
- **WHEN** a `workers` entry sets `polling_interval: 10` and no `fallback_polling_interval`
- **THEN** the backend builds, and the worker's `fallback_polling_interval` is 10
