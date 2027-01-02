# Spec Delta

## Purpose

Define immutable object, subject-set and tuple values, their exact text and UTF-8 rules, explicit wildcard contexts, domain-object coercion and globally unique ids.

## ADDED Requirements

### Requirement: Reference constructors and exact text forms
`Ref`, `SubjectSet` and `Tuple` SHALL be frozen `Data` values written `ns:id`, `ns:id#relation` and `ns:id#relation@subject` (`Tuple#to_s` omits expiry). Namespaces/relation names are Strings; `Ref`/`SubjectSet` ids are Strings or range-checked Integers converted to decimal. `Tuple.new(object:, relation:, subject:, expires_at: nil)` requires value objects. Invalid types raise `InvalidRefError` (non-`Time`/non-`nil` `expires_at` raises `ArgumentError`). Parsers accept only exact forms.

#### Scenario: Round trip
- **WHEN** `Tuple.parse("folder:7#viewer@group:eng#member").to_s` is called
- **THEN** it returns `"folder:7#viewer@group:eng#member"`

#### Scenario: Integer id
- **WHEN** `Ref.new("document", 42)` is built
- **THEN** its id is the frozen UTF-8 String `"42"`

#### Scenario: Wrong constructor types
- **WHEN** `Ref.new(:document, "42")` or `SubjectSet.new("group", "eng", :member)` is called
- **THEN** `InvalidRefError` is raised without calling `to_s` on the Symbol

#### Scenario: Malformed text
- **WHEN** a parser receives a missing, empty or extra namespace, id, relation or subject component
- **THEN** `InvalidRefError` is raised

### Requirement: Exact UTF-8 validation
Stored namespaces, names and ids SHALL contain well-formed UTF-8. UTF-8 and 7-bit US-ASCII Strings are accepted; US-ASCII is copied byte for byte as UTF-8. Every other encoding and malformed UTF-8 raises `InvalidRefError` in references or `SchemaError` in the schema DSL. Validate encoding before lengths or regexes. Never transcode, scrub, retag arbitrary bytes, normalize Unicode or case-fold.

#### Scenario: Malformed UTF-8
- **WHEN** an id is tagged as UTF-8 but contains byte `0xFF`
- **THEN** construction or parsing raises `InvalidRefError` before a regex, not an encoding-related `ArgumentError`

#### Scenario: Non-UTF-8 strings are not retagged
- **WHEN** an id is ASCII-8BIT, even with bytes that could be UTF-8, or is UTF-16
- **THEN** `InvalidRefError` is raised without transcoding or retagging

#### Scenario: ASCII-only strings
- **WHEN** an id or namespace is valid 7-bit US-ASCII
- **THEN** it is accepted without changing its bytes and exposed as frozen UTF-8

### Requirement: Id length, characters and ordering
Ids SHALL contain 1 to 255 Unicode codepoints, not bytes. Reject U+0000, every Unicode `Cc` control, every Unicode `White_Space` codepoint, `#`, `@` and `:`. Namespace and relation names use the schema name rule. Ids and names compare exactly, including case and Unicode composition, and sort by ascending unsigned UTF-8 bytes; composed and decomposed spellings are distinct and `"10"` sorts before `"9"`.

#### Scenario: Codepoint length
- **WHEN** ids contain 255 and 256 non-ASCII codepoints respectively
- **THEN** the first is accepted and the second raises `InvalidRefError`, regardless of UTF-8 byte length

#### Scenario: Explicitly rejected id characters
- **WHEN** an id contains a space, non-breaking space, newline, NUL, another `Cc` control, `#`, `@` or `:`
- **THEN** `InvalidRefError` is raised

#### Scenario: Exact comparison and ordering
- **WHEN** ids include `"Alice"`, `"alice"`, `"10"`, `"9"`, `"é"` and decomposed `"e\u0301"`
- **THEN** all six remain distinct and byte ordering places `"10"` before `"9"`

### Requirement: Public values and schemas are deeply immutable
Public values and schemas SHALL deep-copy and recursively freeze all Strings, Arrays and Hashes, including nested keys/values: tuple keys, tree/lookup/page lists, subject entries, operands and schema maps. Never retain caller-owned mutable collections. Later input mutation cannot alter equality, hashes, text or Hash keys; exposed nested collections and query results are frozen.

#### Scenario: Mutating constructor input
- **WHEN** a caller builds `ref = Ref.new(namespace, id)`, uses it as a Hash key and mutates both inputs
- **THEN** `ref`, its hash code and its Hash lookup are unchanged

#### Scenario: Mutating an exposed component
- **WHEN** `ref.id`, `tuple.key`, `tree.children` or a String in `schema.subject_types(...)` is mutated
- **THEN** `FrozenError` is raised and the containing value is unchanged

#### Scenario: Mutating schema source collections
- **WHEN** subject Arrays, operand Arrays or their Strings are mutated after `Schema.define`
- **THEN** the compiled schema and query results do not change

### Requirement: Exact wildcard context matrix
`Ref.wildcard(ns)` SHALL be the sole public wildcard constructor, using a private path with no public allow keyword. Acceptance is positional, never taint-based:

| Allowed only | Rejected |
|---|---|
| Tuple subject; opted-in tuple parser/`Coerce`; internal exact reads; read-only CLI `tuples --subject`; exact wildcard `delete_all` | Every object; check/`check_many`/lookup subject; `SubjectSet` id; ordinary constructors/parsers/`Coerce`; CLI `tuples --object` |

#### Scenario: Wildcard check or lookup subject
- **WHEN** `check`, `check_many` or `lookup_objects` receives `Ref.wildcard("user")` as subject
- **THEN** `InvalidRefError` is raised before any store call

#### Scenario: Wildcard subject-set id
- **WHEN** `SubjectSet.new("group", "*", "member")` is called
- **THEN** `InvalidRefError` is raised

#### Scenario: CLI filter matrix
- **WHEN** `hanami authz tuples --subject=user:*` is invoked
- **THEN** the exact wildcard subject filter is accepted

#### Scenario: CLI object filter rejects a wildcard
- **WHEN** `hanami authz tuples --object=document:*` is invoked
- **THEN** the command reports an invalid reference and performs no read

### Requirement: Wildcard tuple parsing
`Ref.new` and `Ref.parse` SHALL reject `*`. `Tuple.new` accepts `Ref.wildcard(ns)` as subject, subject to schema validation. `Tuple.parse` and `Coerce` accept wildcard text only in the tuple-subject position with `allow_wildcard: true`; Sandbox fixtures opt in. Default parsers and every other API position reject it. An allow option never enables a wildcard object or subject-set id.

#### Scenario: Request-facing wildcard text
- **WHEN** `Ref.new("user", "*")`, `Ref.parse("user:*")` or default `Tuple.parse("document:2#viewer@user:*")` is called
- **THEN** `InvalidRefError` is raised

#### Scenario: Developer-written wildcard
- **WHEN** `Tuple.parse("document:2#viewer@user:*", allow_wildcard: true)` is called
- **THEN** its subject is `Ref.wildcard("user")`

#### Scenario: Wildcard object
- **WHEN** `Tuple.parse("document:*#viewer@user:alice", allow_wildcard: true)` is called
- **THEN** `InvalidRefError` is raised because the option applies only to the subject

### Requirement: Bulk deletion subject matching
For `delete_all(subject:)`, an ordinary `Ref` SHALL match plain and subject-set rows with its namespace/id, regardless of subject relation, but exclude wildcard rows. `Ref.wildcard(ns)` matches only exact plain wildcard rows. A `SubjectSet` matches its exact namespace/id/relation. Wildcard deletion requires the value object; text `"ns:*"` goes through ordinary `Coerce` and raises `InvalidRefError`.

#### Scenario: Ordinary Ref deletion
- **WHEN** rows have subjects `group:eng`, `group:eng#member`, `group:eng#admin`, `group:*` and `group:other#member`, and `delete_all(subject: Ref.new("group", "eng"))` runs
- **THEN** only the first three `group:eng` rows are removed; `group:*` and `group:other#member` remain

#### Scenario: Exact wildcard deletion
- **WHEN** rows have subjects `user:*`, `user:alice` and `user:alice#member`, and `delete_all(subject: Ref.wildcard("user"))` runs
- **THEN** only exact `user:*` rows are removed

#### Scenario: Exact SubjectSet deletion
- **WHEN** rows have subjects `group:eng#member` and `group:eng#admin`, and deletion uses `SubjectSet.new("group", "eng", "member")`
- **THEN** only `group:eng#member` rows are removed

#### Scenario: Wildcard delete text is not enabled
- **WHEN** `writer.delete_all(subject: "user:*")` is called
- **THEN** `InvalidRefError` is raised before deletion; the caller must pass `Ref.wildcard("user")`

### Requirement: Tuple expiry and identity
A `Tuple` SHALL be unique on `(object, relation, subject)`, exposed as `key`, which is also the sort key using exact UTF-8 byte ordering. `expires_at` MUST be converted to UTC and truncated to whole seconds; `live?(now)` is false from `expires_at` on.

#### Scenario: Sub-second expiry
- **WHEN** a tuple is built with `expires_at` of 12:00:00.9 in another time zone
- **THEN** its `expires_at` is the same instant in UTC truncated to 12:00:00

#### Scenario: Expired at the boundary
- **WHEN** `live?(now)` is called with `now` equal to `expires_at`
- **THEN** it returns false

### Requirement: Domain objects through an explicit refs map
Reference APIs SHALL accept domain objects whose classes are listed in `refs`. `Coerce` recognizes `Ref`/`SubjectSet` and exact `String` text before consulting `refs` ancestor mappings. A String mapping selects that namespace and reads `#id`; matching tries class then ancestors, first listed wins. Conversion never falls back to `to_s` or name-based discovery. Unmapped classes raise `InvalidRefError` naming the class and setting.

#### Scenario: Mapped object
- **WHEN** `refs` maps `Structs::Document => "document"` and `checker.ref(document)` is called for id 42
- **THEN** it returns `Ref("document", "42")`

#### Scenario: Subclass override
- **WHEN** a parent class and subclass are both listed
- **THEN** a subclass instance uses the subclass mapping

#### Scenario: Unlisted class
- **WHEN** an object of an unlisted class is passed
- **THEN** `InvalidRefError` names the class and `refs` setting

### Requirement: Callable refs are boot-checked and use-checked
At boot, String mappings SHALL name declared namespaces and callables SHALL be checked without invocation. On use, invoke `mapping.call(domain_object)` with one positional argument; arity errors and callable exceptions propagate unchanged before store access. Require a `Ref` and validate shape, schema namespace and wildcard position across Checker and Writer (`InvalidRefError` / `UnknownNamespaceError`); non-callable namespace checks follow design §3.6.

#### Scenario: Callable is not invoked at boot
- **WHEN** an engine boots with a callable mapping that records invocations
- **THEN** boot checks callability and its invocation count remains zero

#### Scenario: Invalid mapping at boot
- **WHEN** a mapping value is neither a namespace String nor callable
- **THEN** `ConfigurationError` is raised and the value is not invoked

#### Scenario: Callable receives the domain object
- **WHEN** a lambda records its argument and returns `Ref.new("document", "42")`
- **THEN** coercion calls it once with the original domain object as the only positional argument and returns that Ref

#### Scenario: Callable has incompatible arity
- **WHEN** a zero-arity lambda is used for coercion
- **THEN** Ruby's `ArgumentError` propagates unchanged before store access; boot does not invoke the lambda to discover it

#### Scenario: Callable raises
- **WHEN** the mapping callable raises a sentinel application error
- **THEN** that same error propagates unchanged before store access and is not converted to `InvalidRefError`

#### Scenario: Callable returns a non-Ref
- **WHEN** a mapping callable returns a String
- **THEN** `InvalidRefError` is raised before store access

#### Scenario: Callable returns an unknown namespace
- **WHEN** a mapping callable returns `Ref.new("missing", "42")` for a check
- **THEN** `UnknownNamespaceError` is raised and no store method is called

### Requirement: Globally unique ids
Ids MUST be globally unique within their namespace across the whole app and every tenant, and never reused while tuples for them remain. The gem SHALL treat equal ids as one object and the documentation MUST state this requirement prominently.

#### Scenario: Per-tenant ids collide
- **WHEN** two tenants both write tuples for `document:42`
- **THEN** the engine treats them as one object, so documentation requires UUIDs or tenant-prefixed ids for such apps

### Requirement: Tuples from domain objects
`writer.tuple(object:, relation:, subject:, expires_at: nil)` SHALL build a `Tuple` through `Coerce`, so mapped domain objects can be used when writing. `Tuple.new` MUST accept only value objects for its object and subject.

#### Scenario: Owner tuple for a new document
- **WHEN** `writer.write(writer.tuple(object: doc, relation: :owner, subject: current_user))` runs with both classes mapped
- **THEN** the tuple `document:<doc id>#owner@user:<user id>` is written
