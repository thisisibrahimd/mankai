# mankai-workflows-sql

SQL persistence store for `mankai-workflows`, built on Sequel and sharing the database connection
of `mankai-jobs-sql`.

Supports PostgreSQL, MySQL, MariaDB, and SQLite. Every query uses Sequel's DSL and bound
parameters—no raw SQL string interpolation—and runs inside the same database transaction as
`mankai-jobs-sql` so history events and enqueued jobs commit or roll back atomically.

## Requirements

- Ruby 3.3 or later
- `mankai-workflows` (`~> 0.1.0`)
- `mankai-jobs-sql` (with `in_transaction: :join` and `on_hung: :report`, the defaults)
- Sequel (`>= 5.0`)
- PostgreSQL 16+, MySQL 9.7+, MariaDB 12.3+, or SQLite 3

## Installation

Add both gems to your `Gemfile`:

```ruby
gem "mankai-workflows", group: [:default, :cli]
gem "mankai-workflows-sql", group: [:default, :cli]
```

Generate the migration and apply it:

```bash
bundle exec hanami workflows install
bundle exec hanami db migrate
```

If you are upgrading an existing Phase 1 schema to add Phase 2 composition tables and columns
(updates, search attributes, memo, child links, suspension, heartbeats, and async completion
tokens), generate the additive upgrade migration:

```bash
bundle exec hanami workflows install --upgrade
bundle exec hanami db migrate
```

To customize the table prefix (validated against `/\A[a-z_][a-z0-9_]*\z/`):

```bash
bundle exec hanami workflows install --table-prefix=wf_
```

Then match `config.table_prefix = "wf_"` in `config/providers/workflows.rb`.

## Database sharing and transactional commits

`mankai-workflows-sql` always uses `jobs_backend.transaction_database` (there is no separate
database setting). When `mankai-jobs-sql` uses a dedicated gateway (for example
`gateway: "db.gateways.jobs"`), workflow tables automatically live on that same database so
workflow history writes and job enqueues share one transaction.

The `workflows` provider checks at boot that `mankai-jobs-sql` is configured with
`in_transaction: :join` and `on_hung: :report`.

## Schema

`Mankai::Workflows::SQL::Migration` creates seven tables (prefixed with `workflow_` by default):

| Table | Purpose |
|---|---|
| `workflow_runs` | One row per workflow run (status, close reason, input, memo, result, error, continuation count, child lineage, history length, timestamps). |
| `workflow_open_runs` | Enforces at most one open run per `workflow_id` and tracks `suspended` state across PostgreSQL, MySQL, MariaDB, and SQLite without partial unique indexes. |
| `workflow_events` | Append-only event history (`(run_id, seq)` primary key). |
| `workflow_activities` | Activity state, attempt fencing counter, retry policy, timeouts, heartbeat timestamp/details, `cancel_requested`, uniquely indexed SHA-256 `token_digest`, and last error. |
| `workflow_timers` | Durable timer deadlines and fired/cancelled state. |
| `workflow_updates` | Idempotent synchronous update requests, SHA-256 request digests, status, and durable replies. |
| `workflow_search` | Typed, indexed search attributes (`string_value`, `integer_value`, `time_value`, `boolean_value`) for `Client#list(where:)`. |

All timestamps (`started_at`, `closed_at`, `updated_at`, `fire_at`, `heartbeat_at`,
`workflow_updates.created_at`, `workflow_search.time_value`) are normalized to UTC before writing
and returned as UTC `Time` values regardless of host `TZ` or `Sequel.database_timezone`.

When a payload `config.codec` is configured, all payload columns (`input`, `memo`, `result`,
`error`, `workflow_events.data`, `workflow_activities.last_error`,
`workflow_activities.heartbeat_details`, `workflow_updates.data`, and `workflow_updates.reply`)
store encoded bytes only. Indexed columns in `workflow_search` remain
plaintext so SQL queries can filter and range-scan them directly.

## Hanami diagnostics

On Hanami 3.1+, `mankai-workflows-sql` declares `hanami_diagnostics` gemspec metadata so
`Mankai::Workflows::SQL::Diagnostics::MissingTables` inspects missing workflow tables and Phase 2
upgrade columns on the development error page and prints the exact `hanami workflows install` (or
`hanami workflows install --upgrade`) and `hanami db migrate` commands.

## Standalone Ruby usage

You can apply the schema and construct the SQL store directly against any Sequel database:

```ruby
require "sequel"
require "mankai/workflows"
require "mankai/workflows/sql"

db = Sequel.connect("sqlite://tmp/workflows.sqlite3")
Mankai::Workflows::SQL::Migration.apply(db)

store = Mankai::Workflows::SQL::Store.new(db: db, table_prefix: "workflow_")
```

## License

MIT. See [LICENSE](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-workflows-sql/LICENSE).
