# How ids work

An *id* names one thing, such as a job, a workflow run, or an event, so that code, logs, and
databases can refer to it. mankai-id builds ids from lowercase ULIDs, optionally after a prefix
that says what the id names, such as `run_01m97z4a80cvee2qxk7qncpq03`.

This page explains why mankai-id uses ULIDs, why it accepts only lowercase, how it parses prefixes
and delimiters, and how its generation modes differ. For the methods and their results, see
the [mankai-id reference](../reference/id/index.md).

## Why ULIDs

A [ULID](https://github.com/ulid/spec) is a 128-bit value: a 48-bit timestamp in milliseconds,
followed by 80 random bits. Written in Crockford base32, it's 26 characters long, and the
timestamp comes first.

Because the timestamp comes first, sorting ULIDs as strings sorts them by creation time. This
ordering has the following benefits:

- A database index on a ULID column receives new values at its end, like an auto-incrementing
  key, instead of at random positions.
- Listing records by id lists them in creation order, without a separate time column.
- You can read an id's creation time from the id itself, for example while you debug.

A random UUID has none of these properties, and an auto-incrementing integer needs the database
to assign it. Any process can generate a ULID on its own.

## Why only lowercase

Crockford base32 is case-insensitive, so `01M97Z4A80…` and `01m97z4a80…` encode the same value.
Stored as strings, though, they're different: string comparison, unique indexes, and hash keys
treat them as two ids.

mankai-id keeps one spelling. It generates lowercase ULIDs, and its parsing methods reject any
other case instead of converting it. Conversion happens only when you call `ULID.normalize`, at
the boundary where ids enter your app from another system. Every id inside your app then has
exactly one spelling, and a mixed-case id can't reach your database by accident.

## Prefixes and delimiters

A prefix makes an id self-describing: `run_…` and `evt_…` can't be mistaken for each other in a
log line or a support ticket. A prefix is 1 to 63 lowercase letters, and a delimiter separates it
from the ULID.

A ULID always has 26 characters, so mankai-id parses an id from its end: the last 26 characters
are the ULID, and the rest must be the prefix and the delimiter. Because parsing never searches
for the delimiter, the delimiter can be any short string without whitespace, including letters,
digits, or nothing at all.

## Monotonic and deterministic generation

mankai-id generates ULIDs in one of two main modes:

- **Monotonic generation** is the default. Ids from one process always sort in the order that
  the process generated them, even within one millisecond or when the system clock moves
  backwards. Ids from different processes sort only by their millisecond timestamps. A forked
  process, such as a Puma worker or a jobs worker, starts its own sequence with new random bits,
  so it never repeats the ids of the process that forked it.
- **Deterministic generation** takes the time and the source of random bits as arguments, so the
  same arguments always produce the same id. Code that replays recorded work, such as a durable
  workflow engine, needs this mode to create the same ids on every replay.

## Ids aren't secrets

A ULID shows when it was created. In monotonic mode, ids from one process in the same millisecond
differ by one, so anyone who sees one id can guess its neighbors. Use ids to name things, and use
random tokens, such as those from `SecureRandom`, for anything that grants access.

## What's next

- To generate and parse ids, see the [mankai-id reference](../reference/id/index.md).
- For the details of the format, see the [ULID specification](https://github.com/ulid/spec).
