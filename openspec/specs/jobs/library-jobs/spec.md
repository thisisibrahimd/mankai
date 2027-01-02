# jobs/library-jobs Specification

## Purpose
Lets other gems ship jobs that run on mankai-jobs, under reserved `mankai.*` keys mapped
explicitly to container keys, without opening the registry to arbitrary keys.

## Requirements

### Requirement: Explicit library job map
The jobs provider SHALL accept a `library_jobs` setting: a `Hash` mapping non-empty `String` job
keys to non-empty `String` container keys (copied and frozen at initialization without mutating the
caller's hash). Non-`Hash` values or non-`String`/empty entries SHALL raise
`Mankai::Jobs::ConfigurationError` at boot. Only jobs in this map, or in the app's jobs namespace,
SHALL be resolvable.

#### Scenario: Running a library job
- **WHEN** `library_jobs` maps `mankai.workflows.task` to the container key `workflows.jobs.task`
- **AND** a job with key `mankai.workflows.task` is enqueued and performed
- **THEN** the component at `workflows.jobs.task` performs it

#### Scenario: An unmapped reserved key
- **WHEN** a stored job has the key `mankai.unknown.task`, and no library job maps it
- **THEN** resolving it fails with the unknown-job error, exactly as for an unknown app job

#### Scenario: Invalid library_jobs configuration at boot
- **WHEN** `library_jobs` is not a `Hash`, or has a non-`String` or empty key or value
- **THEN** starting the provider raises `Mankai::Jobs::ConfigurationError` before registering components

### Requirement: Reserved key namespace
Library job keys SHALL start with `mankai.`. A `library_jobs` entry with any other key SHALL raise
`Mankai::Jobs::ConfigurationError` at boot. `jobs_namespace` SHALL NOT equal `"mankai"` or start
with `"mankai."`; setting it so SHALL raise `Mankai::Jobs::ConfigurationError` at boot.

#### Scenario: A library key outside the reserved namespace
- **WHEN** `library_jobs` contains the key `workflows.task`
- **THEN** the provider raises `Mankai::Jobs::ConfigurationError` at boot that names the `mankai.` rule

#### Scenario: App jobs namespace colliding with reserved prefix
- **WHEN** `jobs_namespace` is set to `"mankai"` or `"mankai.custom"`
- **THEN** the provider raises `Mankai::Jobs::ConfigurationError` at boot

### Requirement: Library jobs resolve freshly on every use
`Registry::Library` SHALL store only string container keys and SHALL resolve the mapped component
fresh from the container on every enqueue and every perform—never at provider boot and never by
caching the resolved component instance—so library jobs can depend on providers that start later
and honour `Hanami.app.reload`.

#### Scenario: A library job depending on another provider
- **WHEN** the jobs provider boots before the provider that registers `workflows.jobs.task`
- **THEN** boot succeeds
- **AND** enqueuing `mankai.workflows.task` afterwards resolves the component

#### Scenario: Reloading in development
- **WHEN** the container reloads the component registered at `workflows.jobs.task`
- **THEN** the next perform resolves the reloaded component rather than a cached instance

### Requirement: Library jobs must be jobs
The component a library job key resolves to SHALL include `Mankai::Jobs::Performable`; any other
object SHALL be rejected with `UnknownJobError` (returned as `Failure[:unknown_job, message]` by
`Enqueuer#call`).

#### Scenario: A library key mapped to a non-job
- **WHEN** `library_jobs` maps `mankai.workflows.task` to a component that isn't a job
- **THEN** `enqueuer.call` returns `Failure[:unknown_job, message]` saying the component isn't a job

### Requirement: Library jobs ignore slice key prefixes
Library job keys SHALL be stored unchanged, even when the jobs provider belongs to a slice that
prefixes its own job keys. When resolving a mapped container key inside a slice, `Registry::Library`
SHALL check the slice's container first and fall back to the app container (`slice.app`) if the
library provider is registered on the app, tolerating partial slice loading (`HANAMI_SLICES`).

#### Scenario: Enqueuing from a slice
- **WHEN** a jobs provider registered in the `admin` slice enqueues `mankai.workflows.task`
- **THEN** the stored key is `mankai.workflows.task`, not `admin:mankai.workflows.task`
- **AND** resolving it finds `workflows.jobs.task` registered on the app container
