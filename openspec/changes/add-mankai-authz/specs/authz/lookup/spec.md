# Spec Delta

## Purpose

Define the phase 1 `lookup_objects` operation: over-approximate candidate objects from tuples, then independently evaluate every candidate before returning its id. The operation pages ids in binary order and reports page-scoped completeness without allowing discovery, caching, truncation, or a limit to manufacture authorization. Phase 1 has no authorization-proof cache or SQL lookup fast path.

## ADDED Requirements

### Requirement: Lookup returns only independently authorized ids
`lookup_objects` SHALL over-approximate candidates and return only ids whose independent final evaluation is `:yes`, following design §§D5 and 3.5. Discovery MAY share metadata and candidate sets, never authorization proofs or evaluation state. Each candidate receives a fresh memo and full `max_tuples_per_check`. `:no_path` omits definitively; unknown omits and marks the page incomplete. Page-budget interruption MUST NOT change standalone-check arithmetic.

#### Scenario: Exclusion filtered
- **WHEN** alice views documents 1 and 2 but is banned on 2
- **THEN** the lookup returns `["1"]`, and the excluded candidate is not returned merely because discovery found its base relation

#### Scenario: Intersection filtered
- **WHEN** alice owns documents 1 and 2 but can view only the folder of document 1
- **THEN** a lookup of `delete = all(:owner, from(:parent, :view))` returns `["1"]`

#### Scenario: A shared proof cannot hide a standalone depth denial
- **WHEN** checking document 1 memoizes a group path that would let document 2 pass only if that memo were reused at a deeper position, while a fresh standalone check of document 2 denies with `:max_depth`
- **THEN** document 2 is omitted even when document 1 is checked immediately before it, and the page is incomplete

#### Scenario: A shared proof cannot hide a standalone budget denial
- **WHEN** two candidates share a group path and an earlier candidate's memo could make the second cheap, but the second candidate's fresh `max_tuples_per_check` evaluation exhausts its budget and standalone `check` denies with `:limit`
- **THEN** the second candidate is omitted and the page is incomplete; discovery and earlier candidates supply no authorization memo entries to its final check

### Requirement: One page has one snapshot and one evaluation time
One lookup page SHALL read the clock once and run all discovery and final evaluations in one `store.snapshot` at that `now`; internal checks open no snapshot or clock and separate pages use fresh ones. Any store error, even after successful reads, SHALL abort and propagate; it MUST NOT become an incomplete, empty, or partial `Lookup`. See design §3.5, “Input and page boundaries.”

#### Scenario: Expiry and writes cannot split a page
- **WHEN** the clock advances and a transaction changes tuples while a page is running
- **THEN** every discovery and final-check read in that page still uses its original snapshot and original `now`

#### Scenario: Partial chunk failure is not an incomplete result
- **WHEN** normalized subject triples require two chunks, the first chunk returns candidates, and the second chunk raises a database error
- **THEN** the error propagates and no `Lookup` containing the first chunk's ids is returned, whether with `complete: false` or otherwise

### Requirement: Subject inputs are normalized before chunked reads
Store subject reads SHALL follow design §3.5, “Normalized logical subject reads”: normalize and deduplicate triples, binary-sort, chunk at 500, and return empty without a query. `memberships` alone adds `(ns,"*","")` for ordinary Refs; `objects_with` matches exactly supplied triples. Neither infers wildcards from SubjectSets. Discovery follows “Reachable memberships,” including explicit public wildcards and independently checked identity candidates.

#### Scenario: Wildcard-derived group candidates
- **WHEN** `group:eng#member@user:*` and `document:7#viewer@group:eng#member` exist and the lookup subject is `user:bob`
- **THEN** `memberships` implicitly queries `user:*`, discovers `group:eng#member`, and discovery finds document 7 through that group; document 7 is returned only after bob's independent final check allows it

#### Scenario: Objects reads require an explicit wildcard
- **WHEN** `document:2#viewer@user:*` exists and the relation declares `user:*`
- **THEN** candidate discovery includes the wildcard subject explicitly and finds document 2, whereas an `objects_with` read containing only `user:alice` does not infer or return wildcard matches

#### Scenario: SubjectSets do not infer wildcard membership
- **WHEN** membership discovery is called for `group:eng#member` and a wildcard tuple exists for `group:*` but no exact tuple names that subject set
- **THEN** no wildcard triple is added on behalf of the `SubjectSet` input

#### Scenario: Normalization determines chunk count
- **WHEN** 499 distinct ordinary `Ref` inputs survive input deduplication and two of their namespaces already have explicitly supplied wildcard triples
- **THEN** the final wildcard-expanded and deduplicated triple list, not the original input count, is binary-sorted before chunking, each chunk has at most 500 triples, and no duplicate triple is queried twice

#### Scenario: Empty subject input
- **WHEN** `memberships` or `objects_with` receives no normalized subject triples
- **THEN** it returns an empty result without issuing SQL or another physical store query

#### Scenario: Identity through from
- **WHEN** `team.access = from(:grp, :member)`, `team:t1#grp@group:eng` exists and the subject is `group:eng#member`
- **THEN** the lookup of team `access` returns `["t1"]` after the identity candidate passes its independent final check

### Requirement: Chunks return ordered distinct logical results before the global limit
Physical chunks SHALL follow design §3.5: select distinct `(object_namespace,object_id,relation)` for memberships or `object_id` for objects_with, apply eligible `after`, binary-sort, then use the requested limit. Read every nonempty chunk, merge, deduplicate by logical key, binary-sort globally, and only then apply the global limit. Physical duplicates, row order, and chunk boundaries MUST NOT change survivors or hide truncation.

#### Scenario: Duplicate physical matches cannot hide truncation
- **WHEN** `max_lookup_candidates` is 2, documents `"01"`, `"02"`, and `"03"` each match both an ordinary subject and its explicitly supplied wildcard, and a non-distinct chunk could fill its three-row request with duplicate physical matches for `"01"` and `"02"`
- **THEN** the actual chunk returns distinct ordered ids `"01"`, `"02"`, `"03"`, the logical read is recognized as truncated, and it is never treated as complete merely because duplicates could have occupied the chunk limit

#### Scenario: Duplicate results across chunks are merged before limiting
- **WHEN** the same `object_namespace`, `object_id`, and `relation` is returned by two membership chunks and another result sorts between those chunks' results
- **THEN** the duplicate is removed after merging, all logical results are binary-sorted, and the global limit is applied to that deduplicated sequence rather than to either chunk's arrival order

### Requirement: Candidate reads use an N+1 sentinel and a retained-id frontier
Candidate reads SHALL use design §3.5’s N+1/frontier rules and two-limit budget: discard the sentinel, retain at most `N=max_lookup_candidates` (default 2_000), and never use it as candidate, cursor, or frontier. After-eligible frontiers use the last retained id and combine by binary minimum; other truncation is a global cut. Before checks, deduplicate and binary-sort, apply original `after`, then drop ids beyond the smallest frontier.

#### Scenario: One hundred retained ids and two later ids
- **WHEN** `max_lookup_candidates` is 100, the result limit exceeds 100, and an after-eligible direct relation has visible ids `"001"` through `"102"`
- **THEN** the first read requests 101 ids, discards sentinel `"101"`, retains and checks `"001"` through `"100"`, and returns `next_after: "100"` with `complete: false`; the page after `"100"` includes `"101"` and `"102"` and neither sentinel handling nor the frontier skips them

#### Scenario: Smallest frontier wins
- **WHEN** one after-eligible read is truncated with last retained id `"m"`, another has last retained id `"z"`, and a non-truncated read produced a candidate beyond `"m"`
- **THEN** every candidate above `"m"` is dropped before checks, no id above `"m"` is returned, and the frontier cursor is `"m"`

#### Scenario: Sentinel is not the cursor
- **WHEN** a capped read returns retained ids through `"100"` plus sentinel `"101"`
- **THEN** `next_after` for the frontier stop is `"100"`, not `"101"`, and `"101"` is checked on the following page

### Requirement: Cursor validation and after pushdown are position-sensitive
`after` SHALL be nil or a String valid as an ordinary non-wildcard Ref id; the object need not exist. Malformed or non-String values raise `InvalidRefError` before snapshot or store access. Apply design §3.5, “After pushdown and retained frontier”: eligibility is positional, never crosses `from` or namespaces, and is disabled for recursive targets. Specifically, for a non-recursive `from(r, n)` in an after-eligible position, the inner target discovery of `n` crosses `from` and is never after-eligible, while the outer relation read `objects_with(target_namespace, r, discovered_target_refs)` directly produces target ids and is after-eligible. Memo keys include after mode even when nil; the final `id > after` filter always applies independently.

#### Scenario: Malformed cursor touches no store
- **WHEN** lookup is called with `after: "*"` or `after: "bad:id"`
- **THEN** `InvalidRefError` is raised before `store.snapshot`, `memberships`, `objects_with`, or any evaluator store method is called

#### Scenario: Cursor object need not exist
- **WHEN** lookup is called with `after: "400"`, no object has id `"400"`, and a visible object has id `"500"`
- **THEN** the cursor is valid and the visible id `"500"` is returned when its independent check allows it

#### Scenario: Recursive folders after a cursor
- **WHEN** `folder:1#viewer@user:alice` and `folder:5#parent@folder:1` exist and a recursive lookup of folder `view` is called with `after: "3"`
- **THEN** recursive reads run without pushdown, the final filter removes id `"1"`, and id `"5"` is returned after its independent check

#### Scenario: One name needs both after modes
- **WHEN** `document.view = any(:owner, from(:parent_doc, :owner))`, `document:1#owner@user:alice` and `document:5#parent_doc@document:1` exist, and lookup is called with `after: "3"`
- **THEN** the direct target `owner` read and the outer `parent_doc` read are after-eligible, the inner `from`-source `owner` read is not, their discovery memo entries differ by the after-applied flag, and the lookup returns `["5"]` rather than losing the source candidate `"1"`

#### Scenario: After never crosses an intermediate namespace
- **WHEN** a document target reaches folder candidates through `from` and a folder id greater than the document cursor could otherwise be pushed into the folder read
- **THEN** that folder read receives no document `after` predicate, because id ordering in one namespace cannot bound ids in another

### Requirement: Candidate propagation uses only over-approximating expression positions
Discovery SHALL traverse only candidate-producing positions in design §3.5: relation reads, Symbols, every `any`, first `all`, `but_not` base, and eligible `from(r,n)` (target `n`, then objects pointing through `r`). For relation reads, discovery filters `reachable_subjects` through `schema.allows_subject?(ns, rel, subj)` before calling `objects_with`, and adds `Ref.wildcard(subject.namespace)` only when allowed by the schema for that relation. Other `all` operands and exclusions contribute no candidates or discovery work. This restricts discovery only; each final check evaluates every operand with normal three-valued semantics.

#### Scenario: Recursive from in a check-only operand
- **WHEN** `folder.view = any(:viewer, from(:parent, :view))`, `document.edit = all(:owner, from(:parent, :view))`, document 1 has both an owner tuple for alice and a readable parent folder, and document 2 has only the readable parent folder
- **THEN** lookup discovery takes document candidates only from `owner`, performs no candidate fixpoint for the recursive `from` in the second operand, independently evaluates that operand for document 1, returns `["1"]`, and never returns document 2

#### Scenario: Excluded recursive work is check-only
- **WHEN** `view = but_not(:viewer, :banned)` and `banned` contains a recursive `from`
- **THEN** discovery follows only `viewer`, while the independent final check evaluates the recursive exclusion and denies any candidate for which it is `:yes` or `:unknown`

#### Scenario: Public documents remain over-approximated
- **WHEN** `document:2#viewer@user:*` exists
- **THEN** a lookup of `view` for any matching user includes `"2"` as a candidate and returns it only if the independent check confirms the wildcard path

### Requirement: Recursive SCCs use an exact semi-naive fixpoint
Recursive discovery SHALL implement design §3.5, “Deterministic recursive SCC fixpoint,” exactly: dependency-first SCCs and binary tie orders; round-0 non-recursive seeds and internal Symbol propagation; rounds 1..`max_depth` consuming only prior deltas; then one confirmation round if needed. Confirmation additions are retained with current-round non-`from` propagation, mark a global cut, and seed no further round. Every retained id requires independent authorization.

#### Scenario: Symbol edge inside a recursive group
- **WHEN** `X = any(:Y, :a)`, `Y = any(:b, from(:parent, :X))` and the only tuple is `folder:1#b@user:alice`
- **THEN** round-0 non-`from` propagation adds `"1"` to both `Y` and `X`, and lookup of `X` returns `["1"]` with no fixpoint cut

#### Scenario: Two names recurse through each other
- **WHEN** `folder.view = any(:viewer, from(:parent, :read))` and `folder.read = any(:owner, from(:parent, :view))`
- **THEN** both members share one semi-naive computation, each recursive round consumes only the prior delta, and the final ids agree with independent checks of every returned folder

#### Scenario: Exactly max_depth recursive hops
- **WHEN** a parent chain requires exactly `max_depth` internal `from` hops to propagate a seed to the last folder
- **THEN** rounds 1 through `max_depth` discover that folder, the required confirmation round adds nothing, and no fixpoint cut is recorded

#### Scenario: max_depth plus one recursive hops
- **WHEN** the same construction has one additional folder requiring a hop in the confirmation round
- **THEN** the confirmation round proves that expansion has not converged, its additions and current-round non-`from` propagation are retained only as candidates, the page has a global cut and `complete: false`, no further expansion round runs, and no id is returned without an independent final check

#### Scenario: Deterministic namespace and member ties
- **WHEN** two recursive `from` steps have different allowed target namespaces and two propagation nodes become ready at the same time
- **THEN** namespaces, members, ready-node ties, and id deltas are processed in their specified binary orders, producing identical candidates and frontier decisions across repeated runs and store row orders

### Requirement: Membership and fixpoint truncation stop expansion after the safe current round
Membership and recursive-group discovery SHALL use design §3.5’s semi-naive confirmation and safe-prefix rules. After additions at `max_depth`, exactly one confirmation round runs. A truncated round retains only its ordered deduplicated N+1 prefix for current-round/non-`from` propagation, marks a global cut, and starts no expansion round; sentinels are not deltas. Budget exhaustion stops reads. Non-after-eligible `objects_with` truncation is also a global cut and always forces incompleteness.

#### Scenario: Truncated membership prefix propagates but cannot seed another round
- **WHEN** a membership round has more than `N` logical subject sets and its retained prefix includes a group that feeds a direct document candidate
- **THEN** that group contributes candidates in the current discovery pass, the sentinel set is discarded, the page is globally cut, and no next membership round is issued for either retained or discarded sets

#### Scenario: Truncated recursive delta cannot seed another from round
- **WHEN** a recursive round retains a prefix of newly reached folder ids but its sentinel proves that the delta was truncated
- **THEN** the retained ids complete that round's Symbol/non-`from` propagation and final checks, the lookup is globally cut, and no subsequent recursive `from` round consumes the partial delta

#### Scenario: Membership chain at and beyond max_depth
- **WHEN** one group chain needs exactly `max_depth` membership hops and another needs `max_depth + 1`
- **THEN** the first needs only an empty confirmation round to avoid a cut, while additions for the second in its confirmation round mark a global cut and no further membership expansion occurs

#### Scenario: Global cut beats result-limit completeness
- **WHEN** a non-after-eligible or membership read was truncated but enough retained candidates are independently allowed to reach `max_lookup_results`
- **THEN** the stop reason is `:result_limit` and its cursor is returned, but `complete` remains false because the global cut cannot be localized away

### Requirement: Logical budgets bound reads and rows, not SQL statements or time
Design §3.5, “Two budgets and independent final checks,” SHALL govern `max_tuples_per_lookup` (default 100_000): charge logical calls and merged returned rows for discovery and final checks, never physical statements, bytes, or time; chunking is one call. Discovery uses `N=min(remaining,max_lookup_candidates)`, requests `N+1`, detects budget overflow before candidate truncation, and stops at zero. Page accounting never alters fresh full per-check budgets or arithmetic.

#### Scenario: Chunked read has one logical cost
- **WHEN** a lookup read has 1_001 normalized triples and its three physical chunk queries return a merged, deduplicated logical result
- **THEN** the lookup budget charges one logical row-returning read plus the merged returned rows, not three logical calls, while the store is still permitted to issue exactly three physical queries

#### Scenario: Elapsed time is not a logical budget
- **WHEN** physical chunk queries are slow but their logical call and returned-row charges remain within `max_tuples_per_lookup`
- **THEN** latency alone does not exhaust the budget or make the page incomplete

#### Scenario: Discovery budget exhaustion is global
- **WHEN** discovery exhausts `max_tuples_per_lookup` before final checking can begin
- **THEN** no further store reads are made, the stop reason is `:budget`, the page is incomplete, and any cursor follows the no-checked-candidate budget rule rather than being presented as a successful end

#### Scenario: Two limits on one read are classified in order
- **WHEN** both the lookup budget remaining and `max_lookup_candidates` bound a read and the N+1 row is returned
- **THEN** budget overflow is detected first; candidate truncation applies only when the returned rows fit the logical budget but exceed the candidate cap

### Requirement: Stop reasons, cursors, and page completeness have explicit precedence
The operation SHALL return `Lookup(ids:, complete:, next_after:)` with binary-sorted ids. Apply design §3.5 precedence: `:result_limit` uses the current last-checked id and wins frontier ties; `:budget` uses the last completed check or original `after`; `:frontier` uses the smallest frontier; `:end` uses nil. Global cuts and frontier/budget stops force incomplete. That section also defines checked unknowns, terminal incomplete results, client advancement, and whole-listing completeness.

#### Scenario: Result limit owns a frontier tie without tainting the page
- **WHEN** both `max_lookup_results` and `max_lookup_candidates` are 100, an after-eligible read has visible ids `"001"` through `"102"`, and every check through `"100"` is definitive
- **THEN** the first page stops with `:result_limit`, returns `"001"` through `"100"`, sets `next_after: "100"`, and has `complete: true`; the frontier at `"100"` and unread ids beyond it do not taint that result range, and the next page can return `"101"` and `"102"`

#### Scenario: Frontier stop without a result-limit tie
- **WHEN** the same candidate cap and data are used but `max_lookup_results` exceeds 100
- **THEN** the first page stops with `:frontier`, returns the same retained allowed prefix and cursor `"100"`, but has `complete: false`; the following page's completeness does not retroactively change the first page

#### Scenario: Ordinary result-limited pages can each be complete
- **WHEN** three visible candidates are definitive and `max_lookup_results` is 2
- **THEN** the first page contains the first two allowed ids, uses the second checked id as `next_after`, and is complete for its own range; the second page ends normally with the remaining id and nil cursor, and the whole listing is complete

#### Scenario: Budget retries the interrupted candidate
- **WHEN** the shared lookup budget runs out during the independent check of the third candidate
- **THEN** `next_after` is the second candidate whose check completed, `complete` is false, and the next page checks the third candidate again

#### Scenario: First-candidate exhaustion with a non-nil original cursor
- **WHEN** lookup is called with `after: "040"` and shared-budget exhaustion interrupts candidate `"041"` before any candidate check on this page completes
- **THEN** it returns no newly checked ids, `complete: false`, and `next_after: "040"`; an automatic client detects that `"040"` does not strictly advance and stops instead of looping

#### Scenario: First-candidate exhaustion on a first page is terminal incomplete
- **WHEN** the original `after` is nil and the first candidate's check is interrupted by shared-budget exhaustion
- **THEN** the result is `complete: false, next_after: nil`, which is terminal incomplete and MUST NOT be interpreted as an empty complete listing

#### Scenario: Unknown candidate at normal end
- **WHEN** candidates 1 and 3 are allowed but candidate 2's fresh final check denies with `:max_depth`, and no result-limit, budget, or frontier stop occurs
- **THEN** ids 1 and 3 may be returned, candidate 2 is omitted, and the result is `complete: false, next_after: nil` with stop reason `:end`

#### Scenario: Result range excludes later unchecked work
- **WHEN** the result limit is reached before later candidates are checked and the only truncation is after-eligible truncation entirely beyond the result cursor
- **THEN** those later candidates and that truncation do not make the result-limited page incomplete, although they remain available to later pages

#### Scenario: One incomplete page makes the whole listing incomplete
- **WHEN** an earlier page is incomplete and all later pages, including a normal final page, are complete
- **THEN** the whole listing is still incomplete; clients must not AND only the last two pages or equate a nil final cursor with whole-listing completeness

### Requirement: Pages do not provide a cross-page snapshot or replace an action check
Each page is authoritative only for its own snapshot, `now`, schema, and limits; later pages reuse no prior state, discovery metadata, or memos. Under unchanged conditions and live tuples, an advancing cursor resumes after the last checked id without cursor-induced gaps or duplicates; changes provide no cross-page guarantee. Earlier `complete` flags remain historical. Lookup is a listing aid, never an authorization credential: protected actions MUST perform a fresh check (design §3.5).

#### Scenario: Unchanged data continues without duplicates or gaps
- **WHEN** 1_500 documents remain visible under unchanged schema, limits, and effective live tuples, and the first lookup returns 1_000 definitive ids with `next_after`
- **THEN** using that cursor returns the other 500 with no duplicate or gap, the final page ends normally with nil cursor, and every page is complete

#### Scenario: Mutation between pages
- **WHEN** page 1 returns id `"050"`, then `"075"` is revoked and `"025"` is granted before page 2 is requested with `after: "050"`
- **THEN** page 2 uses a new snapshot and time, does not return the revoked `"075"`, and is not required to recover the newly granted id before its cursor; no cross-page no-gap promise is made for the mutated listing

#### Scenario: Schema, limit, or expiry changes between pages
- **WHEN** pages are requested after a schema deployment, with different lookup limits, or on opposite sides of a tuple's expiry instant
- **THEN** each page is evaluated under its own conditions and the sequence is not presented as one stable snapshot

#### Scenario: Listed object is revoked before the action
- **WHEN** a lookup page lists document 9 and its last grant is revoked before the user attempts to open it
- **THEN** the protected action performs a fresh `check` and denies the action; the earlier lookup result is not an authorization credential

### Requirement: One event per lookup
A lookup SHALL emit one `mankai.authz.lookup` event and MUST NOT emit `check` events for any of its independent internal final evaluations. Fresh memos and full per-check budgets MUST NOT change this instrumentation boundary.

#### Scenario: Metrics not doubled
- **WHEN** a lookup independently checks 20 candidates
- **THEN** one `lookup` event and no `check` events are published
