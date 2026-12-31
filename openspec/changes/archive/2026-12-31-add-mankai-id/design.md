# Design

## Context

This is a new gem in the monorepo. It follows `PRINCIPLES.md`:
- Results as values (5)
- independence from Hanami (12)
- small, focused gems (18)

The gem's users need two things from it. mankai-workflows has to recreate ids during replay, so
generation must accept an injected clock and random source. SQL stores have to size their
columns from the id type.

## Goals / Non-Goals

**Goals:**

- No dependencies beyond dry-monads and Zeitwerk.
- Generating an id with the default secure random source takes about a microsecond.
- Safe to share between threads.

**Non-Goals:**

- UUIDv7 or TypeID conversion. A lowercase ULID after a `_` delimiter is syntactically a valid
  TypeID suffix, but its bits aren't a UUIDv7, and the gem makes no claim of compatibility.
- A database column type or Sequel extension. Stores use `String` columns sized from
  `IdType#length`.
- Ids that must be secret. A ULID exposes its creation time and is partly predictable.

## Decisions

- **Lowercase only, and no implicit normalisation.** Ids are compared as bytes in SQL, Ruby hashes
  and logs, so `Run_01JF…` and `run_01jf…` must not both be accepted. `ULID.normalize` exists for
  input from outside. *Alternative:* case-insensitive parsing, which leads to duplicate keys in
  the stores.
- **Parse from the end.** The ULID part always has 26 characters, so parsing never depends on the
  delimiter's content. That's what makes "any delimiter" possible, even letters or none at all.
  *Alternative:* forbidding delimiters made of letters or digits, which is a needless restriction.
- **Monotonic generation.** If the millisecond hasn't changed since the last id, the generator
  increments the previous random part by one, under a `Mutex`, as the ULID spec's monotonic mode
  does. When the random part would overflow, it raises `Mankai::ID::OverflowError`. That's a
  bug-level event: 2^80 ids in one millisecond.
- **Fork safety by process id.** The monotonic state records the process id that owns it. When
  `Process.pid` differs, as it does in the first call after a fork, the generator starts over with
  fresh `SecureRandom` bits. Otherwise a child would continue the parent's counter and repeat the
  parent's next ids. *Alternative:* a `Process._fork` hook, which patches a core class for every
  library in the process; the pid check needs no patch and costs one `Process.pid` call per id.
- **One prefix and delimiter rule.** `Mankai::ID::PREFIX_FORMAT` and the shared delimiter check
  serve both `IdType.new` and `Mankai::ID.parse`, so ids parsed without a declared type follow the
  same rules. A bad prefix in input is `Failure(:invalid_prefix)`; a bad delimiter argument is a
  programming error and raises `ConfigurationError`.
- **Deterministic mode bypasses monotonic state.** `generate(time:, random:)` computes the id from
  its inputs alone, so replay never depends on what the process generated earlier.
- **The public API:**

  ```ruby
  Mankai::ID::ULID.generate                          # => "01jf8x6r3k9q2m5v7w4y0z1a2b"
  Mankai::ID::ULID.generate(time: t, random: rng)    # deterministic
  Mankai::ID::ULID.parse(str)                        # => Success(str) / Failure(:not_lowercase)
  Mankai::ID::ULID.time(str)                         # => Time (UTC, millisecond precision)
  Mankai::ID::ULID.normalize(str)                    # => Success(lowercase) / Failure(...)
  Mankai::ID::ULID.to_bytes(str) / .from_bytes(bytes)

  RUN = Mankai::ID::IdType.new(prefix: "run", delimiter: "_")   # frozen value object
  RUN.generate                                        # => "run_01jf…"
  RUN.parse(str)                                      # => Success(Mankai::ID::Id) / Failure(:wrong_prefix)
  RUN.valid?(str)  RUN.time(str)  RUN.length          # => true, Time, 30
  Mankai::ID.parse(str, delimiter: "_")              # unknown prefix → Success(Id)
  ```

  `Id` is a `Data` value (`prefix`, `delimiter`, `ulid`, `to_s`, `time`). Errors inherit from
  `Mankai::ID::Error`, except the `ArgumentError` for a `random:` without `bytes` or `rand`.
- **The encoding:** a 128-bit Integer encoded as 26 base32 digits through a lookup table, and
  decoded through a 256-entry table. No string-padding tricks, so it stays fast.

## Risks / Trade-offs

- [Clock moves backwards] → Monotonic mode keeps the last timestamp while the clock is behind it,
  so order is kept within the process. Across processes, ordering is only as good as their
  clocks, and the docs say so.
- [Ids expose creation time] → The reference page says never to use ids as secrets or tokens.
- [A seventh gem to release] → It follows the same changie, release and trusted-publisher setup as
  the other six. AGENTS.md is updated to say seven gems.

## Migration Plan

New gem; nothing to migrate. It's released before mankai-jobs adopts it.
