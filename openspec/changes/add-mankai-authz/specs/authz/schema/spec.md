# Spec Delta

## Purpose

Define the Ruby schema language, deterministic tuple validation and exact graph validation for ambiguous or unsafe schemas.

## ADDED Requirements

### Requirement: Schema definition returns a deeply frozen value
`Mankai::Authz::Schema.define` SHALL evaluate its block with a builder and return a deeply frozen `Schema` as required by the references delta; an empty `Schema.define {}` is valid (`namespaces == []`). It MUST NOT store state on any class. Namespaces without blocks are pure subject namespaces.

#### Scenario: Two schemas in one process
- **WHEN** two schemas are defined consecutively
- **THEN** each is deeply frozen with independent namespaces and no class holds either schema's state

#### Scenario: Pure subject namespace
- **WHEN** `namespace :user` has no block
- **THEN** `user` objects are accepted as subjects and `user` has no relations

#### Scenario: Mutable declaration input
- **WHEN** caller-owned subject Arrays, operand Arrays or Strings are mutated after definition
- **THEN** the schema and its Hash keys do not change, and mutation through query results raises `FrozenError`

### Requirement: Schema names are exact UTF-8 Strings
DSL names SHALL be Symbols, converted only with `Symbol#to_s` and stored as Strings satisfying the references delta's UTF-8 rules. Validate encoding before `/\A[a-z][a-z0-9_]{0,63}\z/`. Relation and permission names share one namespace-local name space. Invalid types, encodings or names and duplicates raise `SchemaError`; never transcode, normalize or case-fold.

#### Scenario: Invalid name encoding
- **WHEN** a DSL name has malformed UTF-8 or an encoding rejected by the references delta
- **THEN** `SchemaError` is raised before the name regex

#### Scenario: Duplicate relation and permission name
- **WHEN** a relation and permission in one namespace have the same name
- **THEN** `SchemaError` names the duplicate declaration

### Requirement: Relation subject types
`relation name, subjects: [...]` SHALL accept unique exact UTF-8 Strings of forms `"ns"`, `"ns#rel"` and `"ns:*"` (duplicate entries raise `SchemaError`), allowing plain objects, subject sets through a relation, and wildcard tuples respectively. A wildcard requires its explicit entry. A subject-set entry naming a permission is invalid.

#### Scenario: Wildcard not declared
- **WHEN** `document:1#editor@user:*` is validated and `editor` lists only `"user"`
- **THEN** the result is `:wildcard_not_allowed`

#### Scenario: Subject set through a permission
- **WHEN** a relation lists `"document#view"` and `view` is a permission
- **THEN** `SchemaError` names the namespace and entry

#### Scenario: Empty subject list
- **WHEN** a relation is declared with `subjects: []`
- **THEN** `SchemaError` identifies the relation before graph construction

### Requirement: Permission operators
`permission(name, expression)` SHALL accept only same-namespace Symbol references, `any` and `all` with at least two operands, `but_not(base, excluded)` and `from(relation, name)`. `Schema.define` uses a zero-argument block in a fresh builder's `instance_eval` context, as design §3.2 specifies. Expressions compile to deeply frozen value objects without arbitrary dispatch; declaration order is preserved.

#### Scenario: Example schema compiles
- **WHEN** the reference schema includes `view = but_not(any(:edit, :viewer, from(:parent, :view)), :banned)`
- **THEN** it compiles and `permission?("document", "view")` is true

#### Scenario: Complete executable builder example
- **WHEN** this exact DSL runs:
```ruby
Mankai::Authz::Schema.define do
  namespace :user
  namespace :group do
    relation :member, subjects: ["user", "group#member"]
  end
  namespace :folder do
    relation :parent, subjects: ["folder"]
    relation :viewer, subjects: ["user", "group#member"]
    permission :view, any(:viewer, from(:parent, :view))
  end
  namespace :document do
    relation :parent, subjects: ["folder"]
    relation :viewer, subjects: ["user"]
    relation :banned, subjects: ["user"]
    permission :edit, all(:viewer, from(:parent, :view))
    permission :view, but_not(any(:edit, :viewer, from(:parent, :view)), :banned)
  end
end
```
- **THEN** it returns a deeply frozen Schema whose document `view` permission contains the declared operands in order

#### Scenario: Missing builder block
- **WHEN** `Schema.define` is called without a block
- **THEN** `ArgumentError` is raised before any schema is retained

#### Scenario: Builder block has a parameter
- **WHEN** `Schema.define` receives a block whose arity is not zero
- **THEN** `ArgumentError` is raised before the block runs

#### Scenario: Permission has no expression
- **WHEN** a permission declaration omits its expression
- **THEN** `SchemaError` identifies the permission before graph construction

#### Scenario: Too few operands
- **WHEN** a permission is `any(:owner)`
- **THEN** `SchemaError` is raised

### Requirement: Schema reference validation
Before cycle analysis, `Schema.define` SHALL reject missing subject namespaces, non-relation or malformed subject entries, missing expression definitions, and `from` over non-plain subjects or a target missing from any permitted namespace. `SchemaError` names the namespace and offending part, so graph edges never point to missing nodes.

#### Scenario: Unknown name in expression
- **WHEN** a permission refers to undeclared `:edti`
- **THEN** `SchemaError` lists the declared names

#### Scenario: from over subject sets
- **WHEN** `from(:viewer, :view)` is used and `viewer` lists `"group#member"`
- **THEN** `SchemaError` is raised

#### Scenario: from target missing in one namespace
- **WHEN** a `from` relation permits two plain namespaces and only one defines the target
- **THEN** `SchemaError` names the namespace missing that target

### Requirement: validate_tuple object-error precedence
`validate_tuple` SHALL return `nil` for an allowed tuple or one reason Symbol. It checks in order: unknown object namespace gives `:unknown_namespace`; absent relation/permission name gives `:unknown_relation`; a permission name gives `:not_a_relation`. Return immediately on the first failure, before subject allowance.

#### Scenario: Object namespace wins
- **WHEN** a tuple has an unknown object namespace, relation and disallowed wildcard
- **THEN** the result is `:unknown_namespace`

#### Scenario: Missing relation wins over subject allowance
- **WHEN** the namespace exists but the relation name is absent and the subject is disallowed
- **THEN** the result is `:unknown_relation`

#### Scenario: Tuple on a permission
- **WHEN** `document:1#view@user:*` is validated and `view` is a permission
- **THEN** the result is `:not_a_relation`, regardless of wildcard allowance

### Requirement: validate_tuple subject-error precedence
Only after object checks pass, `validate_tuple` SHALL check the subject. A wildcard without its exact entry gives `:wildcard_not_allowed`; any other disallowed plain or subject-set subject gives `:subject_not_allowed`. Only the object namespace can cause `:unknown_namespace`; an unknown subject namespace uses the applicable subject reason.

#### Scenario: Wildcard reason follows relation checks
- **WHEN** an existing relation does not declare the subject wildcard's namespace
- **THEN** the result is `:wildcard_not_allowed`, whether or not that namespace exists elsewhere

#### Scenario: Unknown plain subject namespace
- **WHEN** an existing relation receives a plain subject in an undeclared namespace
- **THEN** the result is `:subject_not_allowed`, not `:unknown_namespace`

### Requirement: Exact definition graph
After reference checks, nodes SHALL be every relation/permission `(namespace,name)`. Symbols add `:symbol` edges; `from` adds `:from` edges to that name in every plain target namespace. Occurrences beneath an excluded `but_not` operand are excluded-dominated, including through nesting. Operators and source-relation reads add no edges. Collapse identical source/target/kind/mark edges.

#### Scenario: Excluded mark survives nesting
- **WHEN** `folder.view = but_not(:viewer, any(:banned, from(:parent, :view)))`
- **THEN** the nested `from` self-loop is excluded-dominated and `SchemaError` rejects it

### Requirement: Deterministic SCC traversal
SCC analysis SHALL use Tarjan's algorithm. Roots use ascending `(namespace, name)` UTF-8 byte order. Adjacency uses target-node order, then `:symbol` before `:from`, then non-excluded before excluded. Components are handled in order of their smallest node. These orders also govern deterministic breadth-first paths below.

#### Scenario: Duplicate edges do not change the example path
- **WHEN** duplicate Symbol occurrences create the same edge more than once
- **THEN** they are collapsed and the reported cycle path is identical to a schema with one occurrence

### Requirement: Symbol-only cycles are rejected
In the subgraph containing only `:symbol` edges, every SCC with multiple nodes or a self-loop SHALL raise `SchemaError` before full-graph negation analysis. For an offending SCC, select the lexicographically smallest internal edge by source, target and kind, then use ordered breadth-first search for the shortest target-to-source path. Include that `ns#name -> ...` cycle in the error.

#### Scenario: Symbol-only cycle
- **WHEN** `document.a = any(:b, :owner)` and `document.b = any(:a, :owner)`
- **THEN** `SchemaError` includes `document#a -> document#b -> document#a`

#### Scenario: Symbol self-reference under an operator
- **WHEN** `view = but_not(:viewer, :view)` is declared
- **THEN** `SchemaError` rejects the Symbol-only self-loop before runtime

### Requirement: Full-graph stratified negation
The full graph SHALL contain Symbol and `from` edges. Reject every SCC containing an excluded-dominated internal edge, including a self-loop. An excluded edge outside an SCC is allowed. An SCC without such an edge and with a `from` edge is valid and cut at runtime. This covers direct, indirect, cross-namespace and mixed-edge recursive negation.

#### Scenario: Direct recursion through the excluded side
- **WHEN** `folder.view = but_not(:viewer, from(:parent, :view))`
- **THEN** `SchemaError` rejects the excluded self-loop

#### Scenario: Recursion through the permitted side
- **WHEN** `folder.view = any(:owner, :viewer, from(:parent, :view))`
- **THEN** the schema is accepted and data cycles are cut at runtime

#### Scenario: Acyclic exclusion
- **WHEN** `document.view = but_not(:viewer, :banned)` and `banned` has no path to `view`
- **THEN** the excluded edge alone does not reject the schema

### Requirement: Deterministic recursive-negation cycle paths
For each rejected full-graph SCC, select the lexicographically smallest excluded-dominated internal edge by source, target and kind. Append the shortest target-to-source path inside the SCC using ordered breadth-first search. `SchemaError` SHALL identify the selected edge as excluded and include `ns#name -> ... -> ns#name`.

#### Scenario: Indirect recursion through the excluded side
- **WHEN** `folder.view = but_not(:viewer, from(:parent, :read))` and `folder.read = :view`
- **THEN** the error includes `folder#view -> folder#read -> folder#view`

#### Scenario: Cross-namespace recursive negation
- **WHEN** `document.view = but_not(:viewer, from(:parent, :read))`, `folder.read = from(:parent, :view)`, and parent relations target `folder` and `document` respectively
- **THEN** the error includes `document#view -> folder#read -> document#view`

#### Scenario: Cycle mixing permitted and excluded edges
- **WHEN** `folder.view = any(:owner, from(:parent, :read))` and `folder.read = but_not(:owner, :view)`
- **THEN** the error includes `folder#read -> folder#view -> folder#read`

### Requirement: Schema query API
`Schema` SHALL expose `namespace?`, `namespaces`, `relation?`, `permission?`, `definition`, `subject_types`, `allows_subject?`, `allows_wildcard?`, `subject_set_types` and `validate_tuple` with the exact arguments, returns and missing-name behavior in design §3.2. `subject_set_types` is global. Doctor-only `@api private` `relation_keys` returns frozen pairs without becoming public compatibility API.

#### Scenario: Subject set types
- **WHEN** `subject_set_types` is called on the example schema
- **THEN** it returns the frozen Array `["group#member"]` containing the frozen String `"group#member"`

#### Scenario: Wildcard query is exact
- **WHEN** a relation declares `"user"` but not `"user:*"`
- **THEN** `allows_wildcard?` is false while `allows_subject?` accepts an ordinary user

#### Scenario: Definition and relation subject types
- **WHEN** `definition("document", "viewer")`, `definition("document", "view")`, and `definition("document", "missing")` are queried
- **THEN** they return a frozen `Schema::Relation`, a frozen `Schema::Permission`, and nil respectively; `subject_types` returns entries only for the relation and nil for the permission or missing name

#### Scenario: Subject set types are global
- **WHEN** relations in two namespaces accept `group#member` and one accepts `team#owner`
- **THEN** zero-argument `subject_set_types` returns frozen unique `["group#member", "team#owner"]` in byte order

#### Scenario: Doctor enumerates declared relations
- **WHEN** a declared relation has no stored tuples and another has live and expired rows
- **THEN** `@api private` `relation_keys` includes both frozen namespace/relation pairs in byte order so doctor reports the zero count without making relation enumeration public API
