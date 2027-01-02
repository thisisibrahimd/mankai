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

`Mankai::Workflows::SQL::Migration` creates five tables (prefixed with `workflow_` by default):

| Table | Purpose |
|---|---|
| `workflow_runs` | One row per workflow run (status, close reason, input, result, error, history length, timestamps). |
| `workflow_open_runs` | Enforces at most one open run per `workflow_id` across PostgreSQL, MySQL, MariaDB, and SQLite without partial unique indexes. |
| `workflow_events` | Append-only event history (`(run_id, seq)` primary key). |
| `workflow_activities` | Activity state, attempt fencing counter, retry policy, timeouts, and last error. |
| `workflow_timers` | Durable timer deadlines and fired/cancelled state. |

All timestamps are normalized to UTC before writing and returned as UTC `Time` values regardless
of host `TZ` or `Sequel.database_timezone`.

## Hanami diagnostics

On Hanami 3.1+, `mankai-workflows-sql` declares `hanami_diagnostics` gemspec metadata so
`Mankai::Workflows::SQL::Diagnostics::MissingTables` inspects missing workflow tables on the
development error page and prints the exact `hanami workflows install` and `hanami db migrate`
commands.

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
