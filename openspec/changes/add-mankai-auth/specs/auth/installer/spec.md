# Spec Delta

## Purpose

Defines `hanami auth install`, which writes thin, app-owned actions, views and supporting files,
then prints the configuration the app adds by hand.

## ADDED Requirements

### Requirement: Command availability
`hanami auth install` SHALL be available only when mankai-auth is in the Gemfile's `:cli` group.
Loading the gem without the Hanami CLI SHALL NOT load the command.

#### Scenario: Plain Ruby use
- **WHEN** `mankai/auth` is required in a script without Hanami
- **THEN** no CLI constants are loaded

### Requirement: Generated files
The installer SHALL write the following into the app, or the slice named by `--slice`:

- actions, views and templates for sign-in, sign-out and sign-up;
- the same for password reset, confirmation, unlock and account settings (password, email,
  sessions, reauthenticate, delete);
- an `Auth::Authentication` base-action module (carrying `# auto_register: false` so Hanami's
  container skips registering the mixin module, with `current_principal` calling
  `auth.current.call(request, response)`);
- an `Auth::SignUp` `Dry::Operation` (`app/operations/auth/sign_up.rb`) wrapping `auth.sign_up`
  and app user creation in a single transaction;
- an `Auth::Deliver` notifier;
- a locale file.

#### Scenario: Fresh install
- **WHEN** `hanami auth install` runs in a new app
- **THEN** it prints `Created <path>` for each generated file

### Requirement: Never overwrite
The installer SHALL skip any file that exists, print `Skipped <path> (exists)`, and SHALL NOT edit
routes, settings, providers or any existing file.

#### Scenario: Running twice
- **WHEN** the installer runs a second time
- **THEN** every file is reported as skipped, and no file changes

### Requirement: Printed instructions
After writing files, the installer SHALL print four things: the routes to add, the `auth_secret`
setting (`Types::String.constrained(min_size: 32)`), a provider file with every required setting, and the hasher gem to add to the Gemfile.

#### Scenario: Reading the output
- **WHEN** the installer finishes
- **THEN** the output includes `setting :auth_secret` and `config.rate_limiter`

### Requirement: Thin generated actions
Generated actions SHALL only do the following: parse params, call one auth or app operation (for
example `operations.auth.sign_up` for transactional sign-up + user insert), sign in or redirect,
and render. They SHALL contain no security decisions, transactions, token handling or password
logic.

#### Scenario: Reviewing the sign-in action
- **WHEN** a reviewer reads the generated sign-in action
- **THEN** it calls `auth.authenticate`, then `auth.session.sign_in`, and maps failures to messages

### Requirement: Generic failure messages
The generated sign-in action SHALL show one message for `:invalid_credentials`, `:locked` and
`:disabled`. It SHALL show a distinct message only for `:unconfirmed` and `:rate_limited`.

#### Scenario: Locked account message
- **WHEN** a locked account tries to sign in through the generated action
- **THEN** the page shows the same message as a wrong password

### Requirement: Scanner-safe emailed links
Generated actions for emailed links (confirm, reset, email change, unlock, invitation) SHALL render
a page on GET and change state only on a CSRF-protected POST, so link scanners can't consume them.

#### Scenario: Mail scanner prefetch
- **WHEN** a mail security scanner GETs a confirmation link
- **THEN** the account stays unconfirmed until the user submits the page

### Requirement: State changes only on POST
Generated routes SHALL use POST or DELETE for sign-out, revoke and every state change, never GET.
The installer SHALL print that the generated forms rely on Hanami's CSRF protection, which is on
when sessions are enabled.

#### Scenario: GET sign-out
- **WHEN** a GET request is sent to the sign-out path
- **THEN** the route doesn't match, and the user stays signed in

### Requirement: Notifier with jobs
When mankai-jobs is bundled (detected using an exact `LoadError#path` guard), the generated
notifier SHALL enqueue a generated delivery job with `kind`, `account_id` and `email`. The job
SHALL send to `email`, and issue a token only when `Delivery#token_purpose` names one. Otherwise
the notifier SHALL deliver inline.

#### Scenario: Jobs available
- **WHEN** the installer runs in an app that bundles mankai-jobs
- **THEN** it writes a notifier that enqueues `"jobs.auth.deliver"` and the job class

#### Scenario: Notice to the old address
- **WHEN** the generated job handles `:email_changed` after an email change
- **THEN** the mail goes to the old address carried in the job's `email`

### Requirement: Slice installs
With `--slice NAME`, the installer SHALL validate `NAME` against `/\A[a-z_][a-z0-9_]*\z/` (rejecting
invalid names with `ConfigurationError` or non-zero exit before writing any file), generate into
the slice, and print a provider using `session_key` `mankai.auth.NAME`, `remember_cookie`
`NAME_auth_remember`, slice-prefixed settings (for example `ADMIN__AUTH_SECRET`), and
`table_prefix` `NAME_auth_`. The migration SHALL use that prefix.

#### Scenario: Admin slice next to the app
- **WHEN** `hanami auth install` has run for the app, and then `hanami auth install --slice admin` runs
- **THEN** a second migration for `admin_auth_` tables is written, and the printed provider uses `mankai.auth.admin`

#### Scenario: Invalid slice name
- **WHEN** `hanami auth install --slice "../evil"` runs
- **THEN** it refuses the slice name without writing any file

### Requirement: SQL migration
With `--backend sql` (the default) and mankai-auth-sql loaded, the installer SHALL write the
migration through the registered `sql` installer. Without the SQL gem loaded, it SHALL print how to
add it.

#### Scenario: SQL gem missing
- **WHEN** `--backend sql` is used without mankai-auth-sql in the `:cli` group
- **THEN** no migration is written, and the output explains how to add the gem
