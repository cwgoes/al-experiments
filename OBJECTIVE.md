# AL Experiments

## Objective

Chicken Scheme prototype of the AL (Anoma-Level language) event-sourcing kernel and object system, intended to validate design decisions before the Elixir implementation.

## Design

### EventLog

The backing memory. A pure append-only list with three operations:

- `(event-log-append event log)` → `(event-id . new-log)`
- `(event-log-scan predicate log)` → list of event-ids
- `(event-log-get event-id log)` → event or `#f`

No other primitive operations. All higher-level queries are derived by scanning and getting.

### Event

A single committed transaction. Contains the net effects of program execution:

- Objects created: `((object-id . behavior) ...)`
- Messages delivered: `((object-id message ...) ...)` (grouped by object)

One event per transaction. The log is a sequence of these.

### Program

A computation with the following operations:

- `(send object-id message)` — send a message to an object, synchronously invoking its behavior and returning the response
- `(read-history)` — read the current object's own message history (implicitly scoped to self)
- `(read-self)` — read the current object's identity
- `(read-caller)` — read the identity of the object that sent the current message (#f for top-level)
- `(create behavior)` — create a new object with the given behavior, return its ID
- `(fail error)` — abort the entire transaction
- Pure computation and return

Behaviors are Code — quoted s-expressions `'(lambda (msg) ...)` — interpreted by the executor via `eval`. This makes behaviors inspectable (they're data), serializable, and mutable via `set-code` messages in history.

### Object

Defined by `(id . code)` where code is `'(lambda (msg) ...)` — a quoted s-expression.

No inherent mutable state. State is derived by the behavior folding over its own message history via `(read-history)`. An object can only read its own history — never another object's. All inter-object information flows through `send`/response.

### Top-level Program

Has a sentinel identity (`(read-self)` returns it) and empty history (`(read-history)` returns `'()`). Ephemeral — exists only for the duration of a single transaction.

### Transaction

The execution of a top-level program:

- **Atomic commit**: on success, net effects (objects created, messages delivered) are packed into a single Event and appended to the log. On failure, nothing is appended.
- **Full rollback**: `fail` anywhere — including in nested behaviors via `send` — aborts the entire transaction.
- **Read-your-writes**: programs see uncommitted effects from completed sends earlier in the same transaction (in-transaction overlay maintained by executor). The current message is not in history during behavior execution — it is recorded after the behavior returns.
- **Synchronous messaging**: `send` invokes the target's behavior immediately; that behavior may recursively `send`. Recursion is unbounded.

### Derived Operations

Used by executor, not exposed as Program operations. Semantically derived from scanning and getting over the EventLog:

- **object-exists?** — scan for a creation event containing that object-id
- **get-behavior** — find the creation event, extract behavior
- **get-history** — scan all events for messages delivered to that id, collect in log order

## Success Criteria

### SC-1: EventLog and core types
**Status:** Done
**Files:** `al.scm` (lines 1–107)
**Verification:** `csi -script al.scm` → 13/13 tests passed

### SC-2: Program operations and transaction executor
**Status:** Done
**Files:** `al.scm` (lines 49–219)
**Verification:** `csi -script al.scm` → tests cover send, read-history, read-self, read-caller, create, fail, atomicity, rollback. Executor uses `eval(current-code(oid, S))` — behaviors are Code (quoted s-expressions), not closures.

### SC-3: Object system and derived operations
**Status:** Done
**Files:** `al.scm` (lines 119–148)
**Verification:** `csi -script al.scm` → tests cover object creation, messaging, derived ops, multi-transaction persistence

### SC-4: Scenario tests and invariant checks
**Status:** Done
**Files:** `al.scm` (lines 224–587), `bank.scm` (lines 218–387)
**Verification:** `csi -script bank.scm` → 36/36 tests (19 core + 17 bank) covering deterministic replay, referential integrity, value conservation, access control, retirement finality, set-code behavior mutation, immutability-by-default, access-controlled upgrades, code inspection

### SC-5: Meta-Object Protocol
**Status:** Done
**Files:** `mop.scm`, `bank-mop.scm`
**Verification:** `csi -script mop.scm` → 35/35 tests (19 core + 16 MOP) covering class creation, slot management, method dispatch, instantiation, access control (`_set-slot`, `_get-class`), single inheritance (method lookup, slot inheritance, method override), dynamic method addition, `mop-super`, and `get-superclass`. `csi -script bank-mop.scm` → 52/52 tests (19 core + 16 MOP + 17 bank) — same bank scenarios as SC-4 rewritten using MOP classes, slots, and method dispatch, validating the design.

*Criteria are exploratory and will be refined as prototypes progress.*

## Scope

**In scope:**
- Chicken Scheme prototype of event-sourcing kernel + object system
- Behaviors as Code (quoted s-expressions), interpreted via `eval`
- Mutable behaviors via `set-code` convention (immutable by default)
- Scenario tests and invariant checks
- Meta-Object Protocol: classes, slots, method dispatch, single inheritance as conventions on the kernel

**Out of scope:**
- Production-ready implementation
- ~~Class hierarchy, inheritance, method dispatch~~ (now in scope: MOP)
- Cached/materialized state
- Asynchronous messaging or step limits
- ~~Inspectable/serializable function representations~~ (now in scope: behaviors are Code)
- Concurrent transaction isolation (single-threaded)
- Cryptographic components (ZK proofs, resource machine)

## Dependencies
- Chicken Scheme 5
- Reference: [AL Roadmap](https://forum.anoma.net/t/a-roadmap-for-al/2562)
- Reference: [AL Abstract Machine Design](https://forum.anoma.net/t/al-design-doc-drafting-the-abstract-machine-for-elixir/2581)
