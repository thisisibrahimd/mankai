# Spec Delta

## ADDED Requirements

### Requirement: Checkpoints enforce the timeout
A checkpoint SHALL raise `Mankai::Jobs::JobTimeoutError` once the run's deadline has passed, after
recording the progress saved so far. A stopping worker SHALL take precedence: the job pauses instead.

#### Scenario: An import that runs out of time
- **WHEN** a resumable job with `timeout: 60` and `retry_on Mankai::Jobs::JobTimeoutError` advances past 60 seconds
- **THEN** its next checkpoint raises `JobTimeoutError`, and the retry resumes from the last saved cursor

#### Scenario: Out of time during a deploy
- **WHEN** a resumable job reaches a checkpoint after its deadline while its worker is stopping
- **THEN** the job pauses without using up an attempt
