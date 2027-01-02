# Spec Delta

## MODIFIED Requirements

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
