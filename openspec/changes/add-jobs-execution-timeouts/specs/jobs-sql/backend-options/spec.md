# Spec Delta

## ADDED Requirements

### Requirement: Hung job options
The backend SHALL accept `hung_after` (3600), `hung_grace` (60), both in seconds, and `on_hung`
(`:report` or `:restart`, default `:report`).

#### Scenario: Restarting on hung jobs
- **WHEN** the backend is built with `on_hung: :restart`
- **THEN** workers restart when one of their runs is hung

#### Scenario: An invalid on_hung value
- **WHEN** the backend is built with `on_hung: :kill`
- **THEN** building the backend raises a configuration error that lists `:report` and `:restart`
