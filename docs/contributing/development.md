# Development

This page is for contributors who change, test, or release the Mankai gems. It shows you how to set
up the repository, run the tests and linters, build these docs, add a changelog entry, and release a
gem. For the contribution workflow and pull request rules, see [Contribute](index.md).

The repository holds seven gems in `gems/`, a separate Hanami demo app in `examples/demo_app`, and
this documentation site in `docs/`. One root `Gemfile` loads all seven gems from their directories;
the gems have no Gemfiles of their own.

Every task is a `make` target. To list them, run `make`. Pass settings as `make` arguments, for
example `make test/jobs RSPEC_ARGS="spec/unit/mankai/jobs/enqueuer_spec.rb"`.

## Set up the repository

Before you begin, install the tools pinned in `mise.toml`: Ruby 4.0.10, Python 3.14.10,
[changie](https://changie.dev) 1.26.0, and ShellCheck 0.11.0. The browser client's tests also need
Node.

To install the root bundle and the demo app's separate bundle, run:

```bash
make deps
```

## Run the tests

To run every gem's specs, with the SQL gems on SQLite, plus the browser client's Node tests, run:

```bash
make test/all
```

Each gem also has its own target. The following table lists the test targets:

| Target | Runs |
|---|---|
| `make test/id` | The `mankai-id` specs |
| `make test/jobs` | The `mankai-jobs` specs |
| `make test/jobs-sql` | The `mankai-jobs-sql` specs, on `DATABASE_URL` (default: SQLite) |
| `make test/cache` | The `mankai-cache` specs |
| `make test/cache-sql` | The `mankai-cache-sql` specs, on `DATABASE_URL` (default: SQLite) |
| `make test/sockets` | The `mankai-sockets` specs |
| `make test/sockets-sql` | The `mankai-sockets-sql` specs, on `DATABASE_URL` (default: SQLite) |
| `make test/js` | The browser client's Node tests |
| `make test/sql-all` | All three SQL gems' specs, on one `DATABASE_URL` |
| `make test/demo` | The demo app's specs, on PostgreSQL at `DEMO_DATABASE_URL` |

`test/core` and `test/sql` are aliases for `test/jobs` and `test/jobs-sql`.

### Run one spec

Each gem's `.rspec` file requires `spec_helper`, so RSpec fails if you run it from the repository
root. To run one spec, pass `RSPEC_ARGS` to the gem's target, or run RSpec from the gem's
directory:

```bash
make test/jobs RSPEC_ARGS="spec/unit/mankai/jobs/enqueuer_spec.rb:42"
cd gems/mankai-jobs && bundle exec rspec spec/unit/mankai/jobs/enqueuer_spec.rb:42
```

### Run the SQL gems on another database

To run the SQL gems on another database, set `DATABASE_URL`:

```bash
make test/sql-all DATABASE_URL=postgres:///mankai_test
```

An empty `DATABASE_URL` counts as unset. The test helper adds `fractional_seconds=true` to MySQL and
MariaDB URLs.

### Run the demo app's specs

`make test/demo` needs PostgreSQL at `DEMO_DATABASE_URL` (default: `postgres:///demo_app_test`),
with the demo app's migrations applied.

1. Prepare the test database:

    ```bash
    cd examples/demo_app && HANAMI_ENV=test bundle exec hanami db prepare
    ```

2. From the repository root, run the specs:

    ```bash
    make test/demo
    ```

## Run the linters

To run every linter, run:

```bash
make lint/all
```

The following table lists the lint targets:

| Target | Description |
|---|---|
| `make lint/all` | Runs ShellCheck, tooling RuboCop, principles checks, quality checks (`rubocop-performance`, `rubocop-rspec`, Reek), and RuboCop in each gem and the demo app. |
| `make lint/shell` | Runs ShellCheck only, at style level. |
| `make lint/tools` | Runs Hanakai RuboCop style checks on tooling under `tools/` and `scripts/*.rb`. |
| `make lint/principles` | Runs deterministic `PRINCIPLES.md` checks (`PRINCIPLES_STRICT=1` for full burndown). |
| `make lint/quality` | Runs `rubocop-performance`, `rubocop-rspec`, and Reek against ratchet baselines (`QUALITY_STRICT=1` for full burndown). |
| `make lint/reek` | Runs Reek smell checks against `tools/quality/reek_baseline.yml`. |
| `make lint/fix` | Applies RuboCop's safe autocorrections in every gem. |
| `make lint/config` | Downloads Hanakai's shared RuboCop config into each gem's `.rubocop.yml`. |

Each gem's `.rubocop.yml` is a pinned copy of the shared RuboCop config from
[Hanakai](https://github.com/hanakai-rb), the organization behind Hanami, dry-rb, and ROM. Don't edit it by
hand; to update it, run `make lint/config`.

To lint one gem, run RuboCop from its directory:

```bash
cd gems/mankai-jobs && bundle exec rubocop
```

Shell scripts follow the [Google Shell Style Guide](https://google.github.io/styleguide/shellguide.html),
except that they keep the `#!/usr/bin/env bash` shebang.

## Test against other databases

The database matrix runs the SQL gems against several versions of PostgreSQL, MySQL, and MariaDB in
containers. Before you begin, install Docker or Podman. On macOS, start the Podman VM first with
`podman machine start`.

The scripts use `docker` when it is installed and `podman` otherwise. To choose one, set
`CONTAINER_RUNTIME`, for example `make db/up CONTAINER_RUNTIME=podman`. A shell alias such as
`alias docker=podman` doesn't work here, because scripts don't expand aliases.

1. Start the databases:

    ```bash
    make db/up
    ```

2. Run the SQL gems on SQLite and on every database that `db/up` started:

    ```bash
    make test/matrix
    ```

    The logs are in `tmp/matrix/`.

3. Stop the databases:

    ```bash
    make db/down
    ```

To print the connection URLs, run `make db/list`. To choose the versions, set
`DB_POSTGRES_VERSIONS`, `DB_MYSQL_VERSIONS`, and `DB_MARIADB_VERSIONS`.

## Continuous integration

The workflows live in `.github/workflows/`:

- `lint.yml` runs `make lint/all` on Ruby 4.0.10. On pull requests, it also runs
  `scripts/changelog-check`, which fails when a gem's `lib/` changed without a changelog entry.
- `test.yml` runs `make test/all` on Ruby 4.0.10, 3.4.13 and 3.3.14, builds every gem, and runs the
  demo app's specs against a PostgreSQL service container. Its `Test result` job passes when every
  other job passed or was skipped.
- `db-matrix.yml` runs the SQL gems on every database in the matrix every night, when you start it
  by hand, or when a pull request has the `ci:databases` label.
- `docs.yml` builds the docs site with `make docs/build` on pull requests. On pushes to `main`, it
  also deploys the site to GitHub Pages.
- `release.yml` publishes a gem when you push its release tag.

Pull requests and pushes run a workflow only when files it depends on change:

- `lint.yml` and `test.yml` always start, but a `changes` job runs `scripts/ci-changes` and skips
  the other jobs when nothing under `gems/`, `examples/demo_app/`, `scripts/`, `tasks/`, the
  `Makefile`, the root `Gemfile` or the workflow itself changed. Markdown files and changelog
  fragments don't count. A skipped job counts as passed, so branch protection can still require
  these checks.
- `docs.yml` runs only when `docs/`, `zensical.toml`, `requirements-docs.txt`, an included
  Markdown file (a gem README, `CONTRIBUTING.md`, `PRINCIPLES.md` or `SECURITY.md`), the docs make
  targets or the workflow changes. To redeploy the site by hand, start the workflow from the
  Actions tab.
- `db-matrix.yml` runs on labeled pull requests only when a SQL gem, the core gem it depends on, or
  the matrix tooling changes.

Require these checks on `main`: `RuboCop, ShellCheck and changelog` from `lint.yml` and
`Test result` from `test.yml`. Don't require `docs.yml` or `db-matrix.yml` checks, or the
individual `Ruby` jobs: a pull request that skips them would wait for those checks forever.

## Build the docs

This site is built with [Zensical](https://zensical.org), pinned in `requirements-docs.txt`. To
install it and preview the site at `http://localhost:8000`, run:

```bash
make docs/deps
make docs/serve
```

To build the site into `site/`, run `make docs/build`. The build fails on broken internal links.

The gem reference pages include each gem's README, so edit the README, not a copy. The site follows
these sections:

- Tutorials, which teach by building one thing, go in `docs/get-started/tutorials/`. Installation
  goes in `docs/get-started/`.
- Guides, which cover one task each, go in `docs/guides/<feature>/`. Production guides go in
  `docs/guides/production/`.
- Reference pages go in `docs/reference/`. Each gem page includes the gem's README.
- Explanation pages, which cover concepts and design, go in `docs/explanation/`.

## Add a changelog entry

Each gem owns its version (`lib/**/version.rb`) and its changelog state (`.changie.yaml` and
`.changes/`). Mankai uses [changie](https://changie.dev) to collect changelog entries as small files
called *fragments*. A pull request that changes a gem's `lib/` adds a fragment to that gem.

To add a fragment, run the following command and answer the prompts:

```bash
make changie/new GEM_NAME=GEM_NAME
```

Replace `GEM_NAME` with the gem's name, for example `mankai-jobs`.

Don't edit `CHANGELOG.md` by hand; changie generates it when you release.

## Release a gem

Each gem is released on its own. Release core gems before the SQL gems that depend on them.

Before you begin, check the SQL gem's dependency. Each SQL gem depends on its core gem with a
`~> x.y.0` constraint. If you bump a core gem's minor or major version, update that constraint in
the SQL gem's gemspec, and release the SQL gem too.

In the following steps, replace these placeholders:

- `GEM_NAME`: the gem's name, for example `mankai-jobs`.
- `VERSION`: the new version, for example `0.2.0`.

1. Prepare the release:

    ```bash
    make release/prepare GEM_NAME=GEM_NAME VERSION=VERSION
    ```

    This command batches the unreleased fragments into `.changes/VERSION.md`, sets the version in
    `lib/**/version.rb`, merges the notes into `CHANGELOG.md`, and refreshes the root and demo app
    lockfiles.

2. Check the release:

    ```bash
    make release/check GEM_NAME=GEM_NAME VERSION=VERSION
    ```

    The check fails if the version file, the `CHANGELOG.md` section, or `.changes/VERSION.md` is
    missing, or if any unreleased fragments remain.

3. Commit `CHANGELOG.md`, `.changes/`, `version.rb`, `Gemfile.lock`, and
   `examples/demo_app/Gemfile.lock`.
4. Merge the commit to `main`.
5. Tag the merged commit, and push the tag:

    ```bash
    git tag gems/GEM_NAME/vVERSION
    git push origin gems/GEM_NAME/vVERSION
    ```

Pushing the tag starts the `release.yml` workflow. The workflow runs in the `release` environment,
so a reviewer must approve it first. The workflow then does the following:

1. Checks the tag, and checks that `gems/GEM_NAME/.changes/VERSION.md` exists.
2. Gets short-lived RubyGems credentials through
   [trusted publishing](https://guides.rubygems.org/trusted-publishing/).
3. Runs `make release/check`.
4. Runs `make release/publish`, which builds the gem into `pkg/`, checks its version, and pushes it
   to RubyGems.
5. Creates a GitHub release with `gems/GEM_NAME/.changes/VERSION.md` as its notes.

CI runs `make release/publish` for you. If CI can't publish, set `GEM_HOST_API_KEY`, and run
`make release/publish GEM_NAME=GEM_NAME VERSION=VERSION` yourself.
