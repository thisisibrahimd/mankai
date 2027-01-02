<img src="../../assets/logo/mankai-logo.svg" alt="Mankai" width="72">

# mankai-id

mankai-id generates and parses lowercase [ULIDs](https://github.com/ulid/spec), optionally after a
prefix such as `run_` or `job_`. Use it when your app needs ids that sort by creation time, show
what they identify, and have one canonical spelling.

This page is the reference for the gem's modules, methods, failure reasons, and errors. To learn
why ids are ULIDs, why the gem accepts only lowercase, and how monotonic and deterministic
generation differ, see
[How ids work](https://github.com/thisisibrahimd/mankai/blob/main/docs/explanation/ids.md).

The gem has no Hanami dependency. It needs Ruby 3.3 or later, dry-monads, and Zeitwerk.

## Installation

To install the gem, follow these steps:

1. Add the gem to your `Gemfile`:

    ```ruby
    # Gemfile
    gem "mankai-id"
    ```

1. Install the bundle:

    ```bash
    bundle install
    ```

1. Require the gem where you use it:

    ```ruby
    require "mankai/id"
    ```

The following example declares an id type for runs, generates an id, and parses it:

```ruby
RUN = Mankai::ID::IdType.new(prefix: "run")

id = RUN.generate         # => "run_01m97z4a80cvee2qxk7qncpq03"
RUN.parse(id)             # => Success(#<data Mankai::ID::Id prefix="run", ...>)
RUN.parse(id).value!.ulid # => "01m97z4a80cvee2qxk7qncpq03"
```

The ids that you generate differ from the ones on this page, because each new id has a new time
and new random bits.

## ULIDs

`Mankai::ID::ULID` works with bare ULIDs: 26 characters of lowercase Crockford base32. The first
10 characters encode the creation time in milliseconds, and the last 16 encode 80 random bits.

### ULID methods

The following table lists the methods of `Mankai::ID::ULID`:

| Method | Returns | Description |
|---|---|---|
| `generate(time: nil, random: nil)` | `String` | Creates a ULID. See [Generation modes](#generation-modes). |
| `parse(str)` | `Success(str)` or `Failure(reason)` | Checks that `str` is a lowercase ULID. Never changes its case. |
| `normalize(str)` | `Success(lowercase)` or `Failure(reason)` | Converts `str` to lowercase, then parses it. |
| `time(str)` | `Time` or `nil` | Gets the creation time in UTC, to the millisecond. Returns `nil` if `str` isn't a valid ULID. |
| `to_bytes(str)` | `String` | Converts a ULID to its 16-byte binary form. Raises `InvalidIdError` if `str` isn't a valid ULID. |
| `from_bytes(bytes)` | `String` | Converts a 16-byte binary string to a ULID. Raises `InvalidIdError` unless `bytes` is exactly 16 bytes. |

The module also defines the following constants:

| Constant | Value |
|---|---|
| `ALPHABET` | `"0123456789abcdefghjkmnpqrstvwxyz"`, the lowercase Crockford base32 alphabet. It has no `i`, `l`, `o`, or `u`. |
| `LENGTH` | `26`, the number of characters in a ULID. |
| `BYTES` | `16`, the number of bytes in a ULID's binary form. |

The following example parses, normalizes, and converts a ULID:

```ruby
ulid = "01m97z4a80cvee2qxk7qncpq03"

Mankai::ID::ULID.parse(ulid)            # => Success("01m97z4a80cvee2qxk7qncpq03")
Mankai::ID::ULID.parse(ulid.upcase)     # => Failure(:not_lowercase)
Mankai::ID::ULID.normalize(ulid.upcase) # => Success("01m97z4a80cvee2qxk7qncpq03")
Mankai::ID::ULID.time(ulid)             # => 2026-12-07 10:00:00 UTC

bytes = Mankai::ID::ULID.to_bytes(ulid) # => 16 bytes, binary encoding
Mankai::ID::ULID.from_bytes(bytes)      # => "01m97z4a80cvee2qxk7qncpq03"
```

`parse` rejects uppercase ULIDs. To accept ULIDs from outside your app, such as uppercase ones
that another system wrote, call `normalize`.

### Generation modes

`generate` works in one of the following modes, depending on its arguments:

- **Monotonic:** With no arguments, the time is now and the random bits come from `SecureRandom`.
  Within one process, every new ULID sorts after the previous one, including across threads:
  - Within the same millisecond, `generate` adds one to the random part of the previous ULID.
  - If the system clock moves backwards, `generate` keeps the previous timestamp.
  - If the random part would overflow within one millisecond, `generate` raises `OverflowError`.
  - In a forked child, `generate` starts over with new random bits, so the child never repeats
    an id that its parent generates.
- **Deterministic:** With both `time:` and `random:`, the result depends only on the arguments.
  The same arguments always produce the same ULID, so code that replays recorded work can create
  the same ids again.
- **Explicit:** With only `time:` or only `random:`, the missing value comes from `Time.now` or
  `SecureRandom`. The result isn't monotonic and isn't repeatable.

`time:` is a `Time`. `random:` is an object that responds to `bytes`, such as `Random.new(42)`,
or to `rand`. The following example generates the same ULID twice:

```ruby
time = Time.utc(2026, 12, 7, 10)

Mankai::ID::ULID.generate(time: time, random: Random.new(42))
# => "01m97z4a80cvee2qxk7qncpq03"
Mankai::ID::ULID.generate(time: time, random: Random.new(42))
# => "01m97z4a80cvee2qxk7qncpq03"
```

## Prefixed ids

A prefixed id is a prefix, a delimiter, and a ULID, such as `run_01m97z4a80cvee2qxk7qncpq03`. You
declare each kind of id as a `Mankai::ID::IdType`.

### Declare an id type

To declare an id type, call `Mankai::ID::IdType.new(prefix:, delimiter: "_")`:

```ruby
RUN = Mankai::ID::IdType.new(prefix: "run")                 # run_01m9...
EVT = Mankai::ID::IdType.new(prefix: "evt", delimiter: "-") # evt-01m9...
```

The arguments follow these rules:

- `prefix` is 1 to 63 lowercase ASCII letters, `a` to `z`.
- `delimiter` is 0 to 8 characters. It can contain letters, digits, and punctuation, or be the
  empty string. It can't contain whitespace or control characters.

An invalid argument raises `Mankai::ID::ConfigurationError` with a message that names the broken
rule. An id type is frozen, and two id types are equal when their prefixes and delimiters are
equal.

The `Mankai::ID` module also defines these rules as the following constants:

| Constant | Value |
|---|---|
| `PREFIX_FORMAT` | `/\A[a-z]{1,63}\z/`, the pattern that every prefix matches. |
| `MAX_DELIMITER_LENGTH` | `8`, the most characters a delimiter can have. |

### IdType methods

The following table lists the methods of `Mankai::ID::IdType`:

| Method | Returns | Description |
|---|---|---|
| `prefix` | `String` | Gets the prefix. |
| `delimiter` | `String` | Gets the delimiter. |
| `generate(time: nil, random: nil)` | `String` | Creates an id: the prefix, the delimiter, and a ULID from `ULID.generate` with the same arguments. |
| `parse(str)` | `Success(Id)` or `Failure(reason)` | Parses an id of this type. |
| `valid?(str)` | `true` or `false` | Checks whether `str` is a valid id of this type. |
| `time(str)` | `Time` or `nil` | Gets the creation time of an id. Returns `nil` if `str` isn't a valid id of this type. |
| `length` | `Integer` | Gets the number of characters in every id of this type. |

`parse` takes the last 26 characters as the ULID, and requires the characters before them to be
exactly the prefix followed by the delimiter. This rule works with any delimiter, including
letters and the empty string. The following example parses ids of the `RUN` type:

```ruby
ulid = "01m97z4a80cvee2qxk7qncpq03"

RUN.parse("run_#{ulid}")
# => Success(#<data Mankai::ID::Id prefix="run", delimiter="_", ulid="01m9...">)
RUN.parse("job_#{ulid}")  # => Failure(:wrong_prefix)
RUN.parse("run-#{ulid}")  # => Failure(:wrong_delimiter)
RUN.valid?("run_#{ulid}") # => true
RUN.length                # => 30
```

`length` counts characters, not bytes. A delimiter outside ASCII, such as `→`, takes more than one
byte, so size byte-limited columns accordingly.

### Parsed ids

`parse` returns a `Mankai::ID::Id`, an immutable value with the following methods:

| Method | Returns | Description |
|---|---|---|
| `prefix` | `String` | Gets the prefix. |
| `delimiter` | `String` | Gets the delimiter. |
| `ulid` | `String` | Gets the lowercase ULID. |
| `to_s` | `String` | Gets the id as a string: the prefix, the delimiter, and the ULID. |
| `time` | `Time` | Gets the creation time of the ULID. |

### Parse ids of several types

When an input can be one of several id types, call `Mankai::ID.parse(str, delimiter: "_")`. It
splits `str` into the prefix, the delimiter, and the ULID, without a declared type:

```ruby
Mankai::ID.parse("evt-01m97z4a80cvee2qxk7qncpq03", delimiter: "-")
# => Success(#<data Mankai::ID::Id prefix="evt", delimiter="-", ulid="01m9...">)
```

The prefix and the delimiter follow the same rules as in a declared id type. An input whose prefix
breaks them returns `Failure(:invalid_prefix)`, and a `delimiter:` that breaks them raises
`Mankai::ID::ConfigurationError`.

`Mankai::ID.parse` accepts any valid prefix. To accept only the types that your app declares,
compare the result's `prefix` with them, or parse the input with each type's `parse` instead.

## Failure reasons

`ULID.parse`, `ULID.normalize`, `IdType#parse`, and `Mankai::ID.parse` return `Failure` instead of
raising an error. The following table lists the failure reasons and the methods that return them:

| Reason | Returned when | Returned by |
|---|---|---|
| `:invalid_type` | The input isn't a `String`. | `IdType#parse`, `Mankai::ID.parse` |
| `:invalid_length` | The input is too short to hold a ULID, or a ULID isn't 26 characters. | Every parsing method |
| `:not_lowercase` | A ULID contains an uppercase letter. | `ULID.parse`, `IdType#parse`, `Mankai::ID.parse` |
| `:invalid_character` | A ULID contains a character outside `ALPHABET`, or `ULID.parse` or `ULID.normalize` gets a value that isn't a `String`. | Every parsing method |
| `:overflow` | A ULID's first character is greater than `7`, so its value doesn't fit in 128 bits. | Every parsing method |
| `:wrong_prefix` | The prefix before the ULID doesn't match the type's prefix. | `IdType#parse` |
| `:wrong_delimiter` | The characters before the ULID aren't the prefix followed by the delimiter. | `IdType#parse`, `Mankai::ID.parse` |
| `:missing_prefix` | Nothing precedes the delimiter. | `Mankai::ID.parse` |
| `:invalid_prefix` | The prefix doesn't match `PREFIX_FORMAT`. | `Mankai::ID.parse` |

## Errors

The gem raises the following errors. All but `ArgumentError` inherit from `Mankai::ID::Error`:

| Error | Raised when |
|---|---|
| `Mankai::ID::ConfigurationError` | `IdType.new` gets an invalid prefix or delimiter, or `Mankai::ID.parse` gets an invalid `delimiter:`. |
| `Mankai::ID::OverflowError` | The random part overflows within one millisecond during monotonic generation, or `time:` is before 1970 or too late to fit in 48 bits of milliseconds. |
| `Mankai::ID::InvalidIdError` | `to_bytes` gets an invalid ULID, or `from_bytes` gets anything other than 16 bytes. |
| `ArgumentError` | `time:` is not a `Time`, `random:` responds to neither `bytes(n)` nor `rand(limit)`, or `random:` returns wrong-length bytes or an out-of-range value. |

## Security

Don't use an id as a secret, such as a password, a session token, or an API key. A ULID shows when
it was created. Ids that one process generates in the same millisecond differ by one, so anyone
who sees one id can guess its neighbors.

## What's next

- To understand the design behind the gem, read
  [How ids work](https://github.com/thisisibrahimd/mankai/blob/main/docs/explanation/ids.md).
- For the ULID format, see the [ULID specification](https://github.com/ulid/spec).
