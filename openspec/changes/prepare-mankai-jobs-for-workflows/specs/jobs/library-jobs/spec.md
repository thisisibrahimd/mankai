# Spec Delta

## Purpose

Lets other gems ship jobs that run on mankai-jobs, under reserved `mankai.*` keys mapped
explicitly to container keys, without opening the registry to arbitrary keys.

## ADDED Requirements

### Requirement: Explicit library job map
The jobs provider SHALL accept a `library_jobs` setting: a map from job keys to container keys.
Only jobs in this map, or in the app's jobs namespace, SHALL be resolvable.

#### Scenario: Running a library job
- **WHEN** `library_jobs` maps `mankai.workflows.task` to the container key `workflows.jobs.task`
- **AND** a job with key `mankai.workflows.task` is enqueued and performed
- **THEN** the component at `workflows.jobs.task` performs it

#### Scenario: An unmapped reserved key
- **WHEN** a stored job has the key `mankai.unknown.task`, and no library job maps it
- **THEN** resolving it fails with the unknown-job error, exactly as for an unknown app job

### Requirement: Reserved key namespace
Library job keys SHALL start with `mankai.`. A `library_jobs` entry with any other key SHALL raise
a configuration error at boot. App job keys can never start with `mankai.`.

#### Scenario: A library key outside the reserved namespace
- **WHEN** `library_jobs` contains the key `workflows.task`
- **THEN** the provider raises a configuration error at boot that names the `mankai.` rule

### Requirement: Library jobs resolve lazily
A library job's component SHALL be resolved from the container when the job is first enqueued or
performed, not when the jobs provider boots, so library jobs can depend on providers that start
later.

#### Scenario: A library job depending on another provider
- **WHEN** the jobs provider boots before the provider that registers `workflows.jobs.task`
- **THEN** boot succeeds
- **AND** enqueuing `mankai.workflows.task` afterwards resolves the component

### Requirement: Library jobs must be jobs
The component a library job key resolves to SHALL include `Mankai::Jobs::Performable`; any other
object SHALL be rejected with the unknown-job error.

#### Scenario: A library key mapped to a non-job
- **WHEN** `library_jobs` maps `mankai.workflows.task` to a component that isn't a job
- **THEN** enqueuing it fails with an error saying the component isn't a job

### Requirement: Library jobs ignore slice key prefixes
Library job keys SHALL be stored unchanged, even when the jobs provider belongs to a slice that
prefixes its own job keys.

#### Scenario: Enqueuing from a slice
- **WHEN** a jobs provider registered in the `admin` slice enqueues `mankai.workflows.task`
- **THEN** the stored key is `mankai.workflows.task`, not `admin:mankai.workflows.task`
