# Spec Delta

## MODIFIED Requirements

### Requirement: Strict resolution
The registry SHALL resolve a stored key only if it is under the jobs namespace or mapped in
`library_jobs`, exists in the container, and resolves to an object that includes `Performable`. It
SHALL never look up a Ruby constant from a stored string.

#### Scenario: A key outside the namespace
- **WHEN** a caller enqueues `repos.user_repo`
- **THEN** the enqueue returns `Failure[:unknown_job, message]`

#### Scenario: A key that isn't a job
- **WHEN** `jobs.helper` resolves to an object without `Performable`
- **THEN** the enqueue returns `Failure[:unknown_job, message]`

#### Scenario: A mapped library key
- **WHEN** `library_jobs` maps `mankai.workflows.task` to a registered job component
- **THEN** enqueuing `mankai.workflows.task` succeeds
