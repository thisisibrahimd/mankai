# jobs/results-and-retries Specification

## Purpose

Defines how a job's return value or exception decides what happens next: success, discard, retry,
snooze or failure, through declared rules, backoff, attempts and a replaceable retry policy.

## Requirements

### Requirement: Results decide the outcome
A job SHALL succeed when it returns `Success` or any non-Result value. `discard(reason)` SHALL
finish it as discarded, not failed. Any other `Failure`, or a raised exception, SHALL be handled
by the rules.

#### Scenario: A plain return value
- **WHEN** a job returns `42`
- **THEN** it succeeds

#### Scenario: Discarding
- **WHEN** a job returns `discard(:obsolete)`
- **THEN** it finishes as discarded, and isn't recorded as failed

### Requirement: Retrying later
`retry_later(reason, wait:)` SHALL schedule the job to run again after `wait` seconds, or after its
backoff when `wait` is omitted, and SHALL use up an attempt from `max_attempts`.

#### Scenario: With default max_attempts
- **WHEN** a job with the default `max_attempts` of 1 returns `retry_later(:busy)`
- **THEN** it fails, because no attempts remain

### Requirement: Snoozing
`snooze(seconds)` SHALL schedule the job to run again after `seconds`, without using up an attempt,
and SHALL count snoozes in `envelope.metadata["snoozes"]`.

#### Scenario: Waiting for an upload
- **WHEN** a job snoozes twice and then succeeds
- **THEN** its attempts count is unchanged, and `metadata["snoozes"]` is 2

### Requirement: Retry and discard rules
`retry_on *errors, attempts: 5, wait: :polynomial, jitter: nil, report: false` and
`discard_on *errors, report: false` SHALL match exception classes, class names as strings, or
failure symbols. Each `retry_on` rule SHALL count its own attempts, and MAY use `:unlimited`.
`max_attempts` SHALL count only the runs that no `retry_on` rule matched.

#### Scenario: A rule for a failure symbol
- **WHEN** a job has `retry_on :rate_limited, attempts: 3` and returns `Failure[:rate_limited, {}]`
- **THEN** it is retried up to 3 times under that rule, regardless of `max_attempts`

#### Scenario: An unmatched error after rule retries
- **WHEN** a job with `max_attempts` of 2 and `retry_on Timeout::Error, attempts: 3` times out twice,
  then raises an error that no rule matches
- **THEN** it is retried once more, because no run has used up `max_attempts` yet

#### Scenario: A rule naming an unloaded class
- **WHEN** a rule names `"Faraday::TimeoutError"`, and that constant isn't loaded
- **THEN** boot succeeds, and the rule matches once such an error is raised

### Requirement: Rule order
The policy SHALL check `discard_on` and `retry_on` rules as one list: a subclass's rules in
declaration order, then its parent class's rules in the same way, and SHALL apply the first rule that
matches. Errors that no rule matches SHALL be retried with the job's backoff until `max_attempts`, then recorded as failed.

#### Scenario: An error matching both kinds of rule
- **WHEN** an error matches a `retry_on` rule and a `discard_on` rule declared after it
- **THEN** the job is retried under the `retry_on` rule

#### Scenario: A subclass rule
- **WHEN** a parent class declares `retry_on StandardError` and its subclass declares
  `discard_on ArgumentError`, and the job raises `ArgumentError`
- **THEN** the job is discarded, because the subclass's rule comes first

### Requirement: Backoff and jitter
The backoff SHALL be `:polynomial` (`attempt**4 + 2` seconds), `:exponential`
(`3 * 2**(attempt - 1)` seconds), a fixed number of seconds, or a callable of `(attempt, error)`,
plus a random jitter as a fraction of the delay.

#### Scenario: Exponential backoff
- **WHEN** a job with `backoff: :exponential` and `jitter: 0` fails its third attempt
- **THEN** the next run is scheduled 12 seconds later

### Requirement: What the runner rescues
The runner SHALL rescue every exception a job raises, including `ScriptError` and `SystemExit`,
and SHALL NOT rescue `SignalException` or `NoMemoryError`.

#### Scenario: A job that calls exit
- **WHEN** a job calls `exit`
- **THEN** the `SystemExit` is handled by the job's rules, and the worker keeps running

### Requirement: Error reporting
The provider's `error_reporter` SHALL receive `(error, {job:, id:, attempts:, status:})` when a job
fails permanently, or when a rule with `report: true` matches.

#### Scenario: A reported discard
- **WHEN** a job has `discard_on :user_missing, report: true` and returns `Failure(:user_missing)`
- **THEN** the error reporter is called, and the job is discarded

### Requirement: Replaceable retry policy
The provider's `retry_policy` SHALL replace the default policy with any object that has the same
`call` contract, returning the job's outcome.

#### Scenario: A custom policy
- **WHEN** an app configures a policy that discards every failure
- **THEN** failing jobs finish as discarded
