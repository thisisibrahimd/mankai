# jobs/provider Specification

## Purpose

Wires mankai-jobs into a Hanami app or slice through a provider source: the components it registers,
its settings, and how slices share or separate job handling.

## Requirements

### Requirement: Registered components
The `jobs` provider source SHALL register `enqueuer`, `backend`, `runner`, `builder` and `registry`
under the provider's namespace (for example `queue.enqueuer`).

#### Scenario: Injecting the enqueuer
- **WHEN** an app registers the provider as `:queue` with `namespace: true`
- **THEN** `Deps["queue.enqueuer"]` resolves the enqueuer

### Requirement: Provider settings and defaults
The provider SHALL accept these settings with these defaults:
- `backend` (`:memory`), `backend_options` (`{}`), `jobs_namespace` (`"jobs"`)
- `middleware` and `enqueue_middleware` (`[]`), `log_jobs` (`true`)
- `retry_policy` and `error_reporter` (`nil`), `serializers` (`[]`), `queue_prefix` (`nil`)
- `capture_locale` (`false`), `recurring` (`{}`), `registry` (`nil`), `library_jobs` (`{}`)
- `id_generator` (prefixed lowercase ULIDs), `logger_key`, `notifications_key`, `i18n_key`, `clock`

#### Scenario: Default backend
- **WHEN** an app registers the provider without setting `backend`
- **THEN** the memory backend is used

#### Scenario: Default id generator
- **WHEN** an app registers the provider without setting `id_generator`
- **THEN** enqueued jobs get `job_` ids

### Requirement: Backend selection
`backend` SHALL accept `:memory`, `:inline`, `:async`, a factory that responds to `call(context)`,
or a backend object. Any other value SHALL raise a configuration error at boot.

#### Scenario: A factory backend
- **WHEN** `backend` is `Mankai::Jobs::SQL.backend(...)`
- **THEN** the provider calls it with a context and uses the backend it returns

### Requirement: Queue prefix
When `queue_prefix` is set, every queue name the provider enqueues to SHALL be stored as the prefix,
an underscore, and the name, including queues given as enqueue options.

#### Scenario: A staging prefix
- **WHEN** `queue_prefix` is `"staging"` and a job on `"default"` is enqueued
- **THEN** it is stored on queue `"staging_default"`

### Requirement: Logger and notifications are optional
Without a component at `logger_key`, logs SHALL go to standard output. Without a component at
`notifications_key`, no events SHALL be published.

#### Scenario: An app without a notifications bus
- **WHEN** the container has no `notifications` component
- **THEN** jobs run normally and no events are published

### Requirement: Slice-qualified keys
A provider registered in a slice SHALL store slice-qualified job keys (`admin:jobs.import`) for
unqualified keys it enqueues. Any runner SHALL resolve qualified keys, and qualified keys SHALL
reach other slices.

#### Scenario: Enqueuing from a slice
- **WHEN** the `admin` slice's enqueuer enqueues `jobs.import`
- **THEN** the stored key is `admin:jobs.import`, and a worker started from the app runs it

#### Scenario: Reaching another slice
- **WHEN** the `admin` slice's enqueuer enqueues `main:jobs.sync`
- **THEN** the key is stored unchanged

### Requirement: Shared runner settings
A slice that shares the app's backend SHALL run its jobs with the app provider's perform-side
settings (middleware, logging, retry policy, error reporter, recurring, locale restoring), and SHALL
apply its own enqueue-side settings.

#### Scenario: Slice enqueue middleware
- **WHEN** a slice's provider sets `enqueue_middleware` and shares the app's backend
- **THEN** that middleware runs for the slice's enqueues, and the app's perform middleware runs
  when the job is performed
