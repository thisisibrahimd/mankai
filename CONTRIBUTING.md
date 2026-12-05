# Contributing

Thanks for helping improve Mankai. The gems follow the design principles in [PRINCIPLES.md](PRINCIPLES.md); read that before writing code.

## Setup

```
make deps
```

This installs the root bundle and the demo app's bundle. Use Ruby 4.0.10 (see `mise.toml`); gemspecs require Ruby 3.3 or newer.

## Working on a gem

Run RSpec from inside the gem directory, or use the gem's root target (`make test/jobs`, `make test/jobs-sql`, `make test/cache`, and so on; `make` lists them all):

```
cd gems/mankai-jobs && bundle exec rspec spec/unit/...:42
make test/jobs RSPEC_ARGS="spec/unit/...:42"
```

The common checks are:

```
make lint/all
make test/all
make build
```

Each package's `.rubocop.yml` is a pinned copy of a shared config. Run `make lint/fix` for safe autocorrections; do not hand-edit the config. `make lint/all` also runs ShellCheck (`make lint/shell` runs it alone). Shell scripts follow the [Google Shell Style Guide](https://google.github.io/styleguide/shellguide.html), with the deliberate exception of the `#!/usr/bin/env bash` shebang.

## Changelog

Every user-visible change needs a changie fragment in the gem that changed:

```
make changie/new GEM_NAME=mankai-jobs
```

CI checks that a pull request touching a gem's `lib/` also adds a fragment in that gem's `.changes/unreleased/`. Do not edit `CHANGELOG.md` by hand; it is generated.

## Pull requests

- Keep one change per pull request and explain the motivation.
- Add specs for new behaviour and keep `make test/all` green on SQLite.
- Mention any new dependency and why it is necessary.
- Do not commit built gems; `pkg/` is ignored and rebuilt by CI.

## Releases

Maintainers follow the release steps in [docs/development.md](docs/development.md#releases). A pushed tag triggers the release, and CI publishes the gem with trusted publishing.
