# jobs/callbacks-and-middleware Specification

## Purpose

Lets jobs and apps hook into enqueueing and running: per-job callbacks, provider-wide perform and
enqueue middleware, and the built-in logging and locale middleware.

## Requirements

### Requirement: Run callbacks
A job SHALL support `before` (a `Failure` stops the run with it), `after` (after a successful
`call`), `around` (must call `run.call` and return its result), and `after_discard` (after a
discard, or a failure with no attempts left), each as a method name or a block.

#### Scenario: A before callback that stops the run
- **WHEN** a `before` callback returns `Failure(:paused)`
- **THEN** `call` doesn't run, and the outcome is handled as that Failure

#### Scenario: after_discard on final failure
- **WHEN** a job fails with no attempts left
- **THEN** its `after_discard` callback runs with the envelope and the error

### Requirement: Callbacks are inherited
Subclasses SHALL inherit their parent's callbacks, settings and rules.

#### Scenario: A shared around callback
- **WHEN** the app's base job defines an `around` callback
- **THEN** it wraps every job that subclasses it

### Requirement: Perform middleware
Perform middleware SHALL be objects with `call(envelope, job)` that yield to the next layer and
return its result. They SHALL wrap every run, outermost first.

#### Scenario: A timing middleware
- **WHEN** `middleware` contains an object that measures `yield`
- **THEN** it sees the duration of every job run

### Requirement: Enqueue middleware
Enqueue middleware SHALL be objects with `call(envelope)` returning an envelope (possibly changed)
or a `Failure` that cancels the enqueue.

#### Scenario: Adding metadata
- **WHEN** enqueue middleware returns `envelope.with(metadata: {"request_id" => "r1"})`
- **THEN** the stored job has that metadata

### Requirement: Built-in logging
With `log_jobs` true, the runner SHALL log the start and end of each job. It SHALL log tagged
structured entries with Hanami's logger, and plain lines with a standard `Logger`.

#### Scenario: Turning logging off
- **WHEN** `log_jobs` is false
- **THEN** no start or end lines are logged

### Requirement: Locale capture
With `capture_locale` true, the enqueuer SHALL store the current I18n locale, and the runner SHALL
run the job inside `i18n.with_locale` for that locale.

#### Scenario: A German request
- **WHEN** a job is enqueued during a request in locale `de` with `capture_locale` on
- **THEN** the job runs in locale `de`
