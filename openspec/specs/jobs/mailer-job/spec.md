# jobs/mailer-job Specification

## Purpose

Delivers Hanami mailers in the background through a ready-made job that apps subclass.

## Requirements

### Requirement: Delivering a mailer
A `Mankai::Jobs::MailerJob` subclass SHALL take `mailer` (a container key) and `input`, and SHALL
call the mailer's `deliver` with `input` as keywords.

#### Scenario: Delivering a welcome mail
- **WHEN** an app enqueues its mailer job with `{mailer: "mailers.welcome", input: {name: "Ada"}}`
- **THEN** `mailers.welcome` delivers with `name: "Ada"`

### Requirement: Only mailer keys
The job SHALL deliver only mailers whose keys start with `mailers.`. Any other key, or an unknown
mailer, SHALL make the job fail.

#### Scenario: A key outside mailers
- **WHEN** the job is enqueued with `mailer: "repos.user_repo"`
- **THEN** the job fails without calling that component

### Requirement: Queue and retries
The job SHALL run on the `mailers` queue by default. A delivery whose result isn't successful SHALL
be retried up to 5 times with exponential backoff. Raised exceptions SHALL follow `max_attempts`.

#### Scenario: An unsuccessful delivery
- **WHEN** the mailer's delivery result isn't successful
- **THEN** the job is retried with exponential backoff, up to 5 times
