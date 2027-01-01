# Spec Delta

## Purpose

Define deterministic three-valued checks with positive-proof cycles, depth-aware memoisation, budgets, ordered batch evaluation and one stable snapshot per call. Limits and failures never supply an allow proof.

## ADDED Requirements

### Requirement: Check returns a Decision
`check` SHALL map `:yes` to `Decision.allow`, `:no` to `deny(:no_path)`, and `:unknown` to `deny(:limit)` if budget was exhausted, else `deny(:max_depth)`. Read the clock once per public call. An unknown branch can be overridden only by these operator rules; it is never itself an allow proof.

#### Scenario: Direct tuple
- **WHEN** `document:42#owner@user:alice` exists and `edit = any(:owner, :editor)`
- **THEN** alice is allowed `edit` on `document:42`

#### Scenario: No path
- **WHEN** no tuple connects `user:bob` to `document:42`
- **THEN** the decision is `deny(:no_path)`

### Requirement: Relation evaluation is ordered and three-valued
For relation `r` on `o`, exact subject set `o#r` SHALL give `:yes` without reads. Otherwise test allowed exact then declared wildcard direct tuples. If neither grants, evaluate live allowed subject sets one hop deeper in `(namespace,id,relation)` byte order. Stop on `:yes`; otherwise unknown beats `:no`. Wildcards never match subject-set subjects.

#### Scenario: Nested groups
- **WHEN** `group:eng#member@group:core#member`, `group:core#member@user:alice` and `document:1#editor@group:eng#member` exist
- **THEN** alice may `edit` `document:1`

#### Scenario: Deterministic subject-set order
- **WHEN** a relation has subject sets `group:9#member` and `group:10#member`
- **THEN** `group:10#member` is evaluated first because byte order places `"10"` before `"9"`

### Requirement: Union and intersection truth and short-circuiting
`any` SHALL evaluate in declaration order, stop at `:yes`, otherwise return `:unknown` if any operand was unknown, else `:no`. `all` SHALL stop at `:no`, otherwise return unknown if any operand was unknown, else `:yes`. Unknown never hides a later decisive operand. Symbol references evaluate on the same object and depth.

#### Scenario: Unknown union branch does not erase proof
- **WHEN** the first `any` operand is unknown and a later operand is `:yes`
- **THEN** evaluation stops at that operand and returns `:yes`

#### Scenario: Unknown intersection branch does not hide denial
- **WHEN** the first `all` operand is unknown and a later operand is `:no`
- **THEN** evaluation returns `:no`

#### Scenario: Unknown intersection prevents allow
- **WHEN** no `all` operand is `:no` but at least one is unknown
- **THEN** the result is unknown, never `:yes`

#### Scenario: Intersection
- **WHEN** alice owns `document:1` but cannot view its parent
- **THEN** `delete = all(:owner, from(:parent, :view))` is denied

### Requirement: from evaluates ordered plain targets like any
`from(r,n)` SHALL read live, schema-allowed plain subjects of `r` in `(namespace,id)` byte order and evaluate `n` on each one hop deeper. It combines targets exactly like `any`, stopping at the first `:yes`. No targets gives `:no`; without a yes, any unknown target gives unknown. Tuple insertion order never changes traversal.

#### Scenario: Inherited from folders
- **WHEN** a three-folder parent chain grants `viewer` to alice at the top
- **THEN** alice may `view` the document

#### Scenario: Empty from
- **WHEN** the source relation has no live allowed plain subjects
- **THEN** `from` returns `:no` without target evaluation

### Requirement: Exclusion never manufactures an allow
`but_not(b,e)` SHALL evaluate `b`; `:no` skips `e` and returns `:no`. Otherwise evaluate `e`; `e = :yes` gives `:no`. Only `b = :yes, e = :no` gives `:yes`. Every other combination gives unknown. Thus unknown exclusion is never treated as no exclusion to grant access.

#### Scenario: Banned subject
- **WHEN** alice is a viewer and also in a `banned` group
- **THEN** `view` is denied

#### Scenario: Excluded side hits a limit
- **WHEN** base is yes and `banned` reaches depth or budget exhaustion
- **THEN** `view` is unknown and denied with that limit reason

#### Scenario: Unknown base with excluded proof
- **WHEN** base is unknown and excluded is yes
- **THEN** the result is no; excluded no or unknown instead gives unknown

#### Scenario: Base denial short-circuits exclusion
- **WHEN** base is no and exclusion would require a read
- **THEN** the result is no and that read is not made

### Requirement: Depth precedes target cycle, memo and store
Evaluation starts at depth 0; subject-set and `from` hops add 1, Symbols do not. Entering a definition SHALL first reject depth above `max_depth` (default 8, range 1..32) as unknown; then detect an active-path cycle; then consult memo; then evaluate and read. A depth refusal performs no target cycle detection, memo lookup or store access.

#### Scenario: Depth precedes a target memo hit or cycle
- **WHEN** a hop would exceed `max_depth` and its target is active or memoised
- **THEN** it is unknown, not the cycle no or memo value, with no target read

#### Scenario: Chain longer than the limit
- **WHEN** a 10-hop group chain is the only path and `max_depth` is 8
- **THEN** the decision is `deny(:max_depth)`

### Requirement: Definitions at max_depth still read their own subjects
At exactly `max_depth`, the evaluator SHALL still permit a definition's identity and direct reads, relation subject-set enumeration and own `from`-subject read. Every deeper target is unknown without target cycle detection, memo or reads. A relation with no grant or subject sets is no. Empty `from` is no; non-empty `from` is unknown unless an enclosing operator finds independent positive proof.

#### Scenario: Direct grant at the boundary
- **WHEN** a relation at exactly `max_depth` has an exact direct grant
- **THEN** that tuple is read and returns yes

#### Scenario: Empty from at the boundary
- **WHEN** `from` at exactly `max_depth` reads no source subjects
- **THEN** that read is permitted and the result is no

#### Scenario: Non-empty from at the boundary
- **WHEN** `from` at exactly `max_depth` reads one or more targets
- **THEN** every target is unknown without target cycle detection, memo or reads

### Requirement: Data cycles use local positive-proof cuts
Re-entering an active `(object,name)` SHALL return no only for that branch with cut pair `{pair}`; it never globally poisons the call. A definition's cut pairs are the union of evaluated children's pairs minus its own. Operators pass unions upward. Only evaluated branches set `unknown_below`. Static recursive negation is rejected by schema, not resolved by runtime cuts.

#### Scenario: Cut branch does not poison another path
- **WHEN** group A reaches cyclic B and also D, D contains alice, and document viewer points to A while banned points to B
- **THEN** `view` for alice is denied alone, and separate `check_many` member checks on A and B allow both

### Requirement: Memoisation is depth-aware and cut-aware
The evaluator SHALL memoise yes with result metadata and computation depth. Memoise no only if cut-free after subtracting its own pair and `unknown_below` is false; never memoise unknown. Reuse yes or eligible no only at requested depth `<=` computed depth, else recompute subject to the depth guard. Active-path cycle detection precedes memo. Hits do no reads and cost no budget.

#### Scenario: Memoised yes is not reused deeper
- **WHEN** `check_many` first computes a group grant within depth 2 and reaches it one hop deeper next
- **THEN** the second check is `deny(:max_depth)`, as when checked alone

#### Scenario: Memoised no is not reused deeper
- **WHEN** a cut-free, unknown-free no memoised at depth 0 is requested at depth 1
- **THEN** it is recomputed

#### Scenario: Cycle detection precedes a memo hit
- **WHEN** an active pair has an earlier completed memo entry
- **THEN** re-entry returns no with that cut pair without consuming the entry

#### Scenario: Unknown not memoised
- **WHEN** a node first hits the depth limit and is later reached shallowly
- **THEN** shallow evaluation reads and can return yes

### Requirement: Budget charging and truncated reads
Before each store call, the evaluator SHALL decrement remaining by 1; below zero exhausts budget without querying. `direct?` costs only 1. After that charge, row reads use `limit: remaining + 1`; rows beyond remaining exhaust budget and yield unknown, never a partial no. Otherwise subtract returned rows. Internal 500-subject chunks count as one store call; memo hits cost nothing.

#### Scenario: Zero budget prevents the next read
- **WHEN** remaining is zero and another store call is required
- **THEN** no query runs and that branch is unknown

#### Scenario: Truncated rows are not a partial denial
- **WHEN** a row read returns more than remaining
- **THEN** its node is unknown and the prefix cannot claim no

### Requirement: Budget exhaustion preserves fail-closed operators
After exhaustion, every required read SHALL yield unknown without querying. An independent later positive proof may still satisfy `any`, but missing or truncated data is never proof of absence. Final unknown maps to `deny(:limit)` even when another branch also reached a depth limit.

#### Scenario: Truncated read inside but_not
- **WHEN** `view = but_not(:viewer, :banned)`, 600 banned groups exist, alice is last and 500 budget remains
- **THEN** alice is denied `view` with `:limit`, never allowed

### Requirement: Current schema filters stored tuples
Direct reads SHALL match only the subject forms declared for the relation on the current schema: for an ordinary `Ref` subject, when both exact (`ns`) and wildcard (`ns:*`) are declared, issue one `direct?(o, r, s, now, wildcard: true)` read; when only exact is declared, issue `direct?(o, r, s, now, wildcard: false)`; when only wildcard is declared, issue `direct?(o, r, Ref.wildcard(s.namespace), now, wildcard: false)`; when neither is declared, issue no `direct?` read. Subject-set subjects are queried with `direct?(o, r, s, now, wildcard: false)` only when their `ns#rel` is allowed. `store.subject_sets(o, r, now)` SHALL be skipped when the relation declares no `ns#rel` subject type. Ignore disallowed stored tuples without following or raising. Disallowed rows returned by a broader row read still consume budget, but the evaluator must not issue a read already known to be disallowed.

#### Scenario: Removed wildcard
- **WHEN** a stored viewer wildcard is no longer declared
- **THEN** `direct?` runs with `wildcard: false`, the wildcard tuple is not matched, and it cannot grant view

#### Scenario: Plain subject removed but wildcard kept
- **WHEN** subjects change from `["user", "user:*"]` to `["user:*"]` and only alice's exact tuple remains
- **THEN** alice is denied because `direct?` queries only `Ref.wildcard("user")` with `wildcard: false` and never matches alice's exact tuple

#### Scenario: Renamed subject-set relation
- **WHEN** a stored subject set names a removed relation
- **THEN** it is ignored without raising

### Requirement: check_many preserves first occurrence and shares state
`check_many` SHALL deduplicate objects by exact `Ref` equality, keeping first occurrences, and return a `Ref`-keyed Hash in that order. All objects must share one namespace. Nonempty input shares one clock reading, snapshot, memo and budget. Empty input validates subject coercion (including subject namespace existence and that any `SubjectSet` names a declared relation rather than a permission) and permission-name syntax, skips only object-namespace-local permission resolution, and returns `{}` without clock, snapshot or store access.

#### Scenario: Duplicates preserve first occurrence
- **WHEN** objects are `[document:2, document:1, document:2]`
- **THEN** the result has two entries ordered `document:2`, `document:1` and evaluates the duplicate once

#### Scenario: Empty input
- **WHEN** objects is empty after valid subject coercion (including declared subject namespace and relation checks) and permission-name syntax validation
- **THEN** the result is `{}`, object-namespace-local permission resolution is skipped, no clock or snapshot is read, no store query runs, and the check event uses `namespace: ""`, the normalized permission String, and zero aggregates

#### Scenario: Mixed namespaces
- **WHEN** objects contains a document and folder
- **THEN** `ArgumentError` is raised before store access

### Requirement: check_many limit outcomes are order dependent
Objects SHALL start in first-occurrence order and each reason is fixed when it finishes. Earlier work consumes shared budget and fills memo, so order may change limit outcomes and allowed counts. After exhaustion, every unstarted object immediately gets `deny(:limit)` without memo lookup or store access, even if a memoised yes exists.

#### Scenario: Shared budget is order dependent
- **WHEN** reversed inputs perform different work before exhausting the shared budget
- **THEN** their per-object limit outcomes may differ while each follows first-occurrence order

#### Scenario: Unstarted object after exhaustion
- **WHEN** one object exhausts budget and a later unstarted object has a memoised yes
- **THEN** the later object is `deny(:limit)` without memo lookup or reads

### Requirement: One stable snapshot per public read
Every nonempty `check`, `check_many`, `expand` and `lookup_objects` call SHALL make all reads in one `store.snapshot`, using its one clock reading. `check_many` never opens a snapshot per object. The documented empty `check_many` fast path performs no clock or snapshot access. The stores delta defines snapshot mechanics; this requirement fixes their evaluator use.

#### Scenario: Concurrent revocation
- **WHEN** one transaction deletes alice's viewer and banned tuples while a check runs
- **THEN** the check sees both or neither, never a combination that allows

### Requirement: Snapshot and database errors propagate
Snapshot and store errors SHALL propagate unchanged. They MUST NOT become unknown, a denial, partial Hash or partial tree.

#### Scenario: Snapshot failure
- **WHEN** `store.snapshot` raises before yielding
- **THEN** that error propagates and no Decision or partial result is returned

#### Scenario: Database failure
- **WHEN** a store read raises during check
- **THEN** the same error propagates and no Decision is returned

### Requirement: Programming errors raise before store access
Wildcard subjects, unknown subject or object namespaces, unknown permissions and subject sets naming permissions SHALL raise `InvalidRefError`, `UnknownNamespaceError` or `UnknownPermissionError` as applicable before store access. They are not three-valued outcomes.

#### Scenario: Misspelled permission
- **WHEN** `check` is called with permission `:edti`
- **THEN** `UnknownPermissionError` lists declared names and no store method runs

#### Scenario: Unknown subject namespace
- **WHEN** `check` receives a well-formed reference in an undeclared subject namespace
- **THEN** `UnknownNamespaceError` is raised before store access
