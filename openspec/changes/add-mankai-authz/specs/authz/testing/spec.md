# Spec Delta

## Purpose

Define the opt-in testing helpers apps use to test their schema and policies: a Sandbox over a memory store, RSpec matchers and Minitest assertions with explanations on failure, and explicitly loaded shared store examples.

## ADDED Requirements

### Requirement: Opt-in loading without framework coupling
Testing helpers, RSpec shared examples, and the Minitest store contract SHALL load only through explicit requires and MUST work for Minitest without loading RSpec.

#### Scenario: Loading contract
- **WHEN** core, testing helpers, shared examples, or Minitest store contract are required in separate child processes
- **THEN** these framework and loader boundaries apply:
`require "mankai/authz"` MUST NOT load `Mankai::Authz::Testing`, RSpec, Minitest, the shared examples, or the store contract. `require "mankai/authz/testing"` SHALL define Sandbox, Matchers and Assertions without requiring or referencing an autoload that loads RSpec or Minitest. A Minitest application MUST be able to require the testing entry point (and `mankai/authz/testing/store_contract`) while `RSpec` is undefined, require `minitest/autorun` itself, and use Assertions or `Testing::StoreContract`. `require "mankai/authz/testing/store_examples"` is the only supported way to register `"a mankai-authz store"`; it is loaded by the including store's RSpec setup, not by the core or testing entry points. Loader and child-process specs MUST prove these boundaries rather than infer them from constants already loaded in the parent process.

#### Scenario: Core require in a child process
- **WHEN** a fresh Ruby child process requires only `mankai/authz`
- **THEN** `Mankai::Authz::Testing` and `RSpec` remain undefined and the shared example name is not registered

#### Scenario: Minitest without RSpec
- **WHEN** a fresh child process requires `mankai/authz/testing` and `mankai/authz/testing/store_contract` while RSpec is not loaded, then requires Minitest and runs Assertions and `StoreContract`
- **THEN** loading, assertions, and the store contract succeed without any RSpec constant or matcher DSL

#### Scenario: Explicit shared example loading
- **WHEN** an RSpec suite requires `mankai/authz/testing/store_examples` and runs `it_behaves_like "a mankai-authz store"`
- **THEN** the examples are available once, while a separate child requiring only `mankai/authz/testing` has no shared example registration

### Requirement: Sandbox construction and fixtures
Sandbox SHALL use a fresh memory store and real Engine, validate developer fixtures and preserve the production wildcard boundary.

#### Scenario: Sandbox and fixture contract
- **WHEN** a Sandbox is constructed with fixture Tuples or Strings, refs and a clock
- **THEN** this construction, validation and isolation contract applies:
`Mankai::Authz::Testing::Sandbox.new(schema:, tuples:, refs: {}, clock: nil)` SHALL allocate a fresh memory store and build a real Checker and Writer through `Engine`. A nil clock selects the normal UTC clock; otherwise the supplied callable is used. The Sandbox exposes `checker` and `writer`, and MAY expose `store` for contract setup. `tuples` is consumed as an Enumerable of developer-authored `Tuple` values or fixture Strings. Strings MUST be parsed with `allow_wildcard: true`, converted to Tuples, validated and written through the real Writer before the Sandbox is returned. A malformed fixture propagates `InvalidRefError`; a schema-invalid fixture MUST raise `ArgumentError` naming the fixture and Writer failure reason instead of returning a partially initialized Sandbox. Fixture wildcard permission does not relax Checker or Writer coercion after construction.

#### Scenario: Wildcard fixture
- **WHEN** a Sandbox is built with fixture String `"document:2#viewer@user:*"` and a schema declaring that wildcard
- **THEN** its Checker allows `view` on `document:2` for any otherwise valid user Ref

#### Scenario: Wildcard object is never a fixture
- **WHEN** fixtures include `"document:*#viewer@user:alice"`
- **THEN** `InvalidRefError` is raised even though fixture parsing permits wildcard subjects

#### Scenario: Request wildcard remains invalid
- **WHEN** the Sandbox was built with a public fixture and its Checker is then called with subject `"user:*"`
- **THEN** `InvalidRefError` is raised and no request value is promoted to a wildcard

#### Scenario: Explicit wildcard Tuple fixture
- **WHEN** fixtures contain `Tuple.new(object: Ref.new("document", "2"), relation: "viewer", subject: Ref.wildcard("user"))`
- **THEN** the same public grant is written without textual wildcard parsing

#### Scenario: Invalid schema fixture
- **WHEN** a fixture String is well formed but uses an undeclared relation
- **THEN** Sandbox construction raises `ArgumentError` containing the fixture text and schema validation reason

#### Scenario: Refs and clock are real Engine inputs
- **WHEN** a Sandbox is built with a domain-object refs mapping and a fake clock, then checks a mapped object around an expiry boundary
- **THEN** the real Checker uses both the mapping and that clock exactly as an Engine built directly would

#### Scenario: Sandboxes do not share state
- **WHEN** two Sandboxes are built and a tuple is written through one writer
- **THEN** the other Sandbox cannot see it

### Requirement: RSpec matchers and diagnostic failures
The opt-in RSpec matchers SHALL execute real checks and explain failed expectations with the Decision and expansion tree.

#### Scenario: Matcher contract
- **WHEN** any provided matcher succeeds, fails or receives invalid input
- **THEN** this matcher and diagnostic contract applies:
`Testing::Matchers` SHALL provide plain matcher factory methods `permit(subject, permission, object)`, `be_allowed` and `be_denied(reason = nil)` suitable for `RSpec.configure { |config| config.include ... }`; the module MUST NOT be named `RSpec`. `permit` calls the actual Checker's `check` once and supports positive and negated expectations. Its positive and negated failure messages MUST include the actual Decision's reason (or `allow`), the requested subject, permission and object, and the text form of the expanded tree. `be_allowed` passes only an allowed Decision. `be_denied` passes a denied Decision with any Symbol reason when reason is nil, or only the exact Symbol when supplied; their failure messages include the actual reason. Passing a non-Symbol expected reason to `be_denied` raises `ArgumentError`, and Checker or expansion exceptions propagate rather than becoming matcher failures.

#### Scenario: Permit failure explains the denial
- **WHEN** `expect(checker).to permit("user:bob", :edit, "document:1")` fails with `deny(:no_path)`
- **THEN** the failure message contains `no_path`, the three requested values and the complete text expansion tree

#### Scenario: Negated permit failure explains the allow
- **WHEN** `expect(checker).not_to permit("user:alice", :edit, "document:1")` fails because the Decision is allowed
- **THEN** the message identifies the allow and includes the expanded path that granted access

#### Scenario: Decision matchers
- **WHEN** `expect(decision).to be_allowed`, `expect(decision).to be_denied`, or `expect(decision).to be_denied(:max_depth)` is evaluated
- **THEN** each accepts only its documented Decision state, and a failure prints the actual reason

#### Scenario: Denied with exact reason
- **WHEN** a Decision is `deny(:max_depth)`
- **THEN** `expect(decision).to be_denied(:max_depth)` passes and `be_denied(:no_path)` fails with a message containing `max_depth`

#### Scenario: Invalid expected reason
- **WHEN** `be_denied("max_depth")` is constructed
- **THEN** `ArgumentError` is raised before any expectation runs

### Requirement: Minitest assertions and diagnostic failures
`Testing::Assertions` SHALL provide `assert_permitted(checker, subject, permission, object)` and `refute_permitted(checker, subject, permission, object)`. They perform a real check and pass for allowed and denied Decisions respectively. On failure they MUST raise `Minitest::Assertion` with the actual reason (or `allow`), requested values and the text form of the expanded tree. They MUST NOT depend on RSpec, swallow Checker errors or return a false denial when expansion fails.

#### Scenario: Minitest permitted assertion
- **WHEN** a Minitest test includes `Testing::Assertions` and calls `assert_permitted` on an allowed check
- **THEN** the assertion passes and increments Minitest's assertion count

#### Scenario: Minitest refuted assertion
- **WHEN** `refute_permitted` receives a denied check
- **THEN** it passes, while an allowed check raises `Minitest::Assertion`

#### Scenario: Minitest failure explains the decision
- **WHEN** `assert_permitted` fails with `deny(:archived)` and `refute_permitted` fails with an allowed Decision
- **THEN** each failure message contains the actual reason, requested values and expanded tree, with no RSpec constant loaded

### Requirement: Shared store examples and Minitest contract interface
The explicitly loaded RSpec shared examples (`mankai/authz/testing/store_examples`) and Minitest store contract module (`mankai/authz/testing/store_contract`, `Mankai::Authz::Testing::StoreContract`) SHALL exercise the Store contract through the documented host-spec interface without backend-specific assumptions.

#### Scenario: Shared example contract
- **WHEN** a memory, SQL or third-party store includes the RSpec shared examples or Minitest `StoreContract`
- **THEN** this coverage, fixture and concurrency contract applies:
The explicitly required RSpec shared examples and Minitest `StoreContract` SHALL exercise the complete Store contract from `authz/stores`: expiry with a fake clock, atomic deletes-first writes, duplicate and no-op counts, `delete_all` matching and batching, every `read` filter and cursor, stats, `objects_with` after-cursors and order, and a stable snapshot during a concurrent write. The including suite defines `store` as a fresh empty store and `new_store` as a lambda returning another handle to the same storage. Examples assert database-independent results only and leave backend-specific malformed persisted rows to that backend's storage specs.

#### Scenario: Third-party store contract
- **WHEN** an app's store suite defines `store` and `new_store` and includes the RSpec shared examples or Minitest `StoreContract` after the explicit require
- **THEN** every contract area above runs against that store without loading the Sandbox or matcher helpers implicitly

#### Scenario: Concurrent snapshot shape
- **WHEN** the snapshot example reads once, starts a writer, reads again before closing the snapshot, then joins the writer after the block
- **THEN** both snapshot reads agree and the post-snapshot handle sees the committed write, without joining the writer inside the snapshot block
