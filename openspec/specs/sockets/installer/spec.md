# sockets/installer Specification

## Purpose

Defines `hanami sockets install`, which copies the browser client into an app and, for the SQL
backend, writes the messages migration.

## Requirements

### Requirement: Copying the client
The installer SHALL copy `mankai-sockets.js` to `app/assets/js/` when hanami-assets is in the
bundle, and to `public/js/` otherwise, and SHALL print the provider, route and session snippets.

#### Scenario: An app without hanami-assets
- **WHEN** an operator runs the installer in an app without hanami-assets
- **THEN** the client is written to `public/js/mankai-sockets.js`

### Requirement: Backend option
`--backend` SHALL accept `sql` (the default) or `memory`. With `sql`, the installer SHALL write the
`create_mankai_sockets_messages` migration if mankai-sockets-sql is loaded and the migration doesn't
exist, and otherwise SHALL print a reminder.

#### Scenario: SQL gem outside the cli group
- **WHEN** an operator runs `hanami sockets install` and mankai-sockets-sql isn't in `:cli`
- **THEN** no migration is written, and a reminder is printed

#### Scenario: Memory backend
- **WHEN** an operator runs `hanami sockets install --backend=memory`
- **THEN** no migration is written
