# Development

The monorepo holds six gems under `gems/`, a separate Hanami demo at `examples/demo_app`, and a
Zensical documentation site under `docs/`. The root `Gemfile` path-depends on all six gems; there are
no per-gem Gemfiles.

## Setup

The toolchain is pinned in `mise.toml`: Ruby 4.0.10, Python 3.14.10, changie 1.26.0 and shellcheck
0.11.0. Node runs the browser client's tests.

```bash
make deps
```

`make deps` installs the root bundle and the demo app's separate bundle. Run `make` to list every
target. Targets take their settings as make arguments, such as `RSPEC_ARGS=...` or
`DATABASE_URL=...`.

## Tests

```bash
make test/all
```

`make test/all` runs every gem's specs, with the SQL gems on SQLite, plus the browser client's Node
tests. Each gem also has its own target:

| Target | Runs |
|---|---|
| `make test/jobs` | `mankai-jobs` specs |
| `make test/jobs-sql` | `mankai-jobs-sql` specs, on `DATABASE_URL` (default: SQLite) |
| `make test/cache` | `mankai-cache` specs |
| `make test/cache-sql` | `mankai-cache-sql` specs, on `DATABASE_URL` (default: SQLite) |
| `make test/sockets` | `mankai-sockets` specs |
| `make test/sockets-sql` | `mankai-sockets-sql` specs, on `DATABASE_URL` (default: SQLite) |
| `make test/js` | the browser client's Node tests |
| `make test/sql-all` | all three SQL gems, on one `DATABASE_URL` |
| `make test/demo` | the demo app's specs, on PostgreSQL at `DEMO_DATABASE_URL` |

`test/core` and `test/sql` are older names for `test/jobs` and `test/jobs-sql`.

To run one spec, pass `RSPEC_ARGS`, or run RSpec from inside the gem directory. Each package's
`.rspec` requires `spec_helper`, so RSpec does not work from the repo root.

```bash
make test/jobs RSPEC_ARGS="spec/unit/mankai/jobs/enqueuer_spec.rb:42"
cd gems/mankai-jobs && bundle exec rspec spec/unit/mankai/jobs/enqueuer_spec.rb:42
```

Run the SQL gems on another database by setting `DATABASE_URL`:

```bash
make test/sql-all DATABASE_URL=postgres:///mankai_test
```

An empty `DATABASE_URL` counts as unset. MySQL and MariaDB URLs get `fractional_seconds=true`
added automatically.

`make test/demo` needs PostgreSQL at `DEMO_DATABASE_URL` (default `postgres:///demo_app_test`) with
the demo's migrations applied:

```bash
cd examples/demo_app && HANAMI_ENV=test bundle exec hanami db prepare
make test/demo
```

## Lint

```bash
make lint/all
```

| Target | Does |
|---|---|
| `make lint/all` | runs ShellCheck on every script, then RuboCop in each package and the demo app |
| `make lint/shell` | runs ShellCheck only, at style level |
| `make lint/fix` | applies RuboCop's safe autocorrections in every package |
| `make lint/config` | refreshes each package's `.rubocop.yml` from Hanakai's shared config (network) |

Each package has its own `.rubocop.yml`, a pinned copy of Hanakai's shared config. Do not edit it by
hand; run `make lint/config` to update it. RuboCop runs from each package directory, as in a Hanakai
gem repo, so you can also lint one package:

```bash
cd gems/mankai-jobs && bundle exec rubocop
```

Shell scripts follow the [Google Shell Style Guide](https://google.github.io/styleguide/shellguide.html),
except that they keep the `#!/usr/bin/env bash` shebang.

## Database matrix

The SQL gems are tested against PostgreSQL, MySQL and MariaDB. Docker is required.

```bash
make db/up
make test/matrix
make db/down
```

`make test/matrix` runs all three SQL gems on SQLite and on every database `db/up` started.
`make db/list` prints the connection URLs; versions come from `DB_POSTGRES_VERSIONS`,
`DB_MYSQL_VERSIONS` and `DB_MARIADB_VERSIONS`. Logs land in `tmp/matrix/`.

## Continuous integration

Workflows live in `.github/workflows/`:

- `lint.yml` runs `make lint/all` on Ruby 4.0.10. On pull requests it also runs
  `scripts/changelog-check`, which fails when a gem's `lib/` changed without a changelog fragment.
- `test.yml` runs `make test/all` on Ruby 4.0.10 and 3.4.13, builds every gem, and runs the demo
  app's specs against a PostgreSQL service container.
- `db-matrix.yml` runs the SQL gems on every database in the matrix nightly, on dispatch, or when a
  pull request has the `full-db-matrix` label.
- `release.yml` publishes a gem when its release tag is pushed.

## Documentation

The site is built with [Zensical](https://zensical.org), pinned in `requirements-docs.txt`.

```bash
make docs/deps
make docs/serve
```

`make docs/serve` previews at <http://localhost:8000>. `make docs/build` produces `site/` and fails on
broken internal links. The gem pages include the gem READMEs directly, so edit the README and the
site follows.

- Tutorials (learning by building one thing) go under `docs/tutorials/`.
- How-to guides (one task each) go under `docs/guides/`.
- Concepts go in `docs/concepts.md`; installation material goes under `docs/get-started/`.

## Changelog

Each gem owns its version (`lib/**/version.rb`) and changie state (`.changie.yaml`, `.changes/`).
A pull request that changes a gem's `lib/` adds a fragment to that gem:

```bash
make changie/new GEM_NAME=mankai-jobs
```

`CHANGELOG.md` is generated by `changie merge`, so do not edit it by hand.

## Releases

Each gem is released on its own. Release core gems before the SQL gems that depend on them.

1. Prepare the release. This batches the unreleased fragments into `.changes/<version>.md`, merges
   them into `CHANGELOG.md`, and refreshes both lockfiles:

    ```bash
    make release/prepare GEM_NAME=mankai-jobs VERSION=0.2.0
    ```

2. Bump `lib/**/version.rb` to the same version if you have not already, then check the release:
   `make release/check GEM_NAME=mankai-jobs VERSION=0.2.0`. It fails if unreleased fragments remain.
3. Commit `CHANGELOG.md`, `.changes/`, `version.rb`, `Gemfile.lock` and
   `examples/demo_app/Gemfile.lock`.
4. Merge to `main`, then tag the merged commit and push the tag:

    ```bash
    git tag gems/mankai-jobs/v0.2.0
    git push origin gems/mankai-jobs/v0.2.0
    ```

The tag runs `release.yml`. It checks the tag, calls `make release/check`, and then gets short-lived RubyGems
credentials through trusted publishing, runs `make release/publish`, and creates a GitHub release
from `gems/<name>/.changes/<version>.md`. The job runs in the `release` environment, so a reviewer
approves it first.

`make release/publish` builds the gem into `pkg/`, checks its version and pushes it. It is what CI
runs; you only run it yourself if CI cannot publish, with `GEM_HOST_API_KEY` set.

Bumping a core gem's minor or major version means updating the `~> x.y.0` constraint in its SQL
gem's gemspec and releasing that SQL gem too.
