# Spec Delta

## Purpose

Define `expand`: a deeply immutable explanation tree using check's snapshot, schema, depth and budget rules, with complete static operators and exact data-truncation and rendering behaviour.

## ADDED Requirements

### Requirement: Expand returns a fully typed Tree
`expand` SHALL return a deeply frozen `Tree` with one clock, snapshot, schema filter, depth limit and budget, accepting any declared relation or permission. Kinds: `:union`, `:intersection`, `:exclusion`, `:relation`, `:from`, `:depth_limit`, `:cycle`. Fields: non-wildcard `Ref` `object`, String `name`, frozen `Array<Ref>` `subjects`, frozen `Array<Tree>` `children`, and three truncation Booleans. Operators use the enclosing definition name; relation/from nodes use their relation `r`.

#### Scenario: Folder-inherited document
- **WHEN** `view` is expanded on a document whose parent folder has viewers
- **THEN** its exclusion base contains a from node with the folder's view subtree

### Requirement: Cycle and depth placeholders preserve their positions
Re-entering an active pair SHALL produce a `:cycle` leaf. A target beyond `max_depth`, or a data-backed node whose required read exhausts budget, SHALL produce `:depth_limit`. Placeholders record the target `object`/`name` (a budget-replaced `:from(r, n)` uses `name: r`), empty subjects/children, and all flags false. Depth refusal precedes target cycle detection and reads. Snapshot/database errors propagate rather than returning a partial tree.

#### Scenario: Cycle in data
- **WHEN** expansion re-enters an active `(object,name)` pair
- **THEN** that target is a cycle leaf and its branch terminates

#### Scenario: Depth limit in data
- **WHEN** a subject-set or from target would exceed `max_depth`
- **THEN** that target is a depth leaf before target cycle detection or reads

### Requirement: Static operator skeleton is never truncated
Expansion SHALL NOT short-circuit. Union/intersection children include every operand in declaration order; exclusion always has base then excluded, including no-path, cycle and limited operands. Symbol references inline the referenced node with its own name. `expand_children_limit` applies only to data-derived lists, never static children; static `children_truncated` is always false.

#### Scenario: Static operands exceed the children limit
- **WHEN** the limit is 1 and a permission is `any(:owner, :editor, :viewer)`
- **THEN** union has all three ordered children and `children_truncated` is false

#### Scenario: Both exclusion children survive limits
- **WHEN** the limit is 1 or the base becomes a depth placeholder
- **THEN** exclusion still has exactly base and excluded children in order

### Requirement: Budget exhaustion retains the static skeleton
After exhaustion, operators SHALL still expand statically until a relation/from needs a read. Each data-backed node that cannot complete its read becomes `:depth_limit` without querying. Already built siblings remain; later data-backed siblings become placeholders. Every operand position and the excluded child remain, with no partial relation/from node.

#### Scenario: Exact budget-exhausted shape
- **WHEN** `document.view = but_not(any(:viewer, :owner), :banned)` and the first viewer read exhausts budget
- **THEN** the root is `:exclusion document:1#view`; its base is `:union document:1#view` with `:depth_limit document:1#viewer` and `:depth_limit document:1#owner` children, and its excluded child is `:depth_limit document:1#banned`
- **AND** no later read runs and every placeholder has empty lists and false flags

### Requirement: Relation and from nodes contain only observed allowed data
Relation `subjects` SHALL contain live allowed plain/wildcard subjects; allowed sets become children. From has empty subjects and one child per allowed plain target. Use exact subject `(namespace,id,relation)` byte order. Stores filter expiry before limits. Discard schema-disallowed returned rows, but count them toward budget/read cap; only retained allowed rows count toward list caps.

#### Scenario: Group grant
- **WHEN** editor has `group:eng#member` and `user:bob` tuples
- **THEN** its node lists user bob and has a child for group eng member

#### Scenario: Stale tuples are filtered
- **WHEN** a read returns expired, schema-removed and live allowed tuples
- **THEN** only live allowed tuples appear; returned non-expired disallowed rows still count toward budget and read cap

### Requirement: Budget and the 10,000-row read cap
After the store-call charge of 1, each relation/from read SHALL use `limit: min(remaining, 10_000) + 1`. Negative remaining or rows above remaining exhausts budget and replaces the whole node with depth_limit. Otherwise rows above 10,000 retain only the first 10,000 and set `read_truncated`; the sentinel is not observed. Fewer rows leave it false. Budget truncation takes precedence when both apply.

#### Scenario: Read cap does not invent list truncation
- **WHEN** 10,001 rows fit budget, the first 10,000 split into 6,000 direct and 4,000 sets, and list cap is 10,000
- **THEN** the node retains 6,000 subjects and 4,000 children, read_truncated is true and both list flags are false

#### Scenario: Budget truncation replaces the node
- **WHEN** returned rows exceed remaining, whether or not they also exceed 10,000
- **THEN** the node is depth_limit with empty lists and all flags false, never a partial read_truncated node

### Requirement: List flags describe only their observed lists
Retained relation rows SHALL split into observed direct subjects and set children; from has observed target children. `expand_children_limit` N (default 100, range 1..10_000) keeps the first N of each list independently. `subjects_truncated` iff observed subjects exceed N; `children_truncated` iff observed children exceed N. Read truncation sets neither; from subjects_truncated is always false.

#### Scenario: Many direct viewers
- **WHEN** 150 allowed direct subjects, no sets and N is 100
- **THEN** 100 subjects are listed; only subjects_truncated is true and read_truncated is false

#### Scenario: Many subject sets
- **WHEN** 150 allowed subject sets, no direct subjects and N is 100
- **THEN** 100 children appear; only children_truncated is true and read_truncated is false

#### Scenario: Read cap and list cap are both visible
- **WHEN** 10,001 allowed direct rows fit budget and N is 100
- **THEN** 100 subjects appear; subjects_truncated and read_truncated are true, children_truncated false

### Requirement: Exact Tree hash representation
`to_h` SHALL have keys in order: `kind:`, `object:`, `name:`, `subjects:`, `children:`, `subjects_truncated:`, `children_truncated:`, `read_truncated:`. Kind is Symbol; object/name/subject text are Strings; children recursively convert to Hashes; flags are Booleans. Every node has all keys. Placeholders have empty lists and false flags; static nodes have complete children and false flags.

#### Scenario: Placeholder hash
- **WHEN** `to_h` is called on depth_limit `document:1#viewer`
- **THEN** it returns `{kind: :depth_limit, object: "document:1", name: "viewer", subjects: [], children: [], subjects_truncated: false, children_truncated: false, read_truncated: false}`

#### Scenario: Recursive hash conversion
- **WHEN** a relation with one subject-set child calls `to_h`
- **THEN** its child is a Hash with all eight keys and no Ref or Tree object leaks into the result

### Requirement: Exact Tree text representation
`to_text` SHALL indent each child level by two ASCII spaces and start lines with `kind object#name`. Nonempty relation subjects append `": "` and comma-space-joined text. Append suffixes in order: `" (+ more)"` for subjects, `" (+ more children)"` for children, `" (+ more rows)"` for read truncation. Render children recursively without synthetic lines; join with `"\n"` and no trailing newline.

#### Scenario: Text with every relation suffix
- **WHEN** relation `document:1#viewer` lists user bob, has all flags true and one cycle child `group:eng#member`
- **THEN** it returns exactly `"relation document:1#viewer: user:bob (+ more) (+ more children) (+ more rows)\n  cycle group:eng#member"`

#### Scenario: Empty relation and placeholder text
- **WHEN** an empty relation and depth placeholder are rendered
- **THEN** their lines are `relation document:1#viewer` and `depth_limit document:1#viewer`, with no colon or synthetic marker
