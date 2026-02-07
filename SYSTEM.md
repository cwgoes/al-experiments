# System

Kernel of the Anoma distributed operating system.

Three essential ideas:

1. **Everything is an object; send is the sole operation.** One data type (s-expressions), one verb (send). Every s-expression — number, pair, program, identity — can receive a message. No distinction between code and data, function and value, address and content.
2. **The ephemeral/persistent distinction is the only boundary.** Ephemeral objects are transparent — no identity, no history, no boundary. Persistent objects have identity, an append-only authenticated log, and opaque internals. All information-flow properties (authentication, audit, opacity, sovereignty) are structural consequences of this single distinction.
3. **State is history, not snapshot.** No mutable state. A persistent object's state is whatever its program derives from its append-only interaction log. Immutability, self-audit, and deterministic replay are inherent rather than imposed.

What follows develops these ideas into a complete specification. The instruction set, built-in set, pair-chain encoding, and atom numbering scheme are one valid instantiation; the essential semantics survive replacement of any of these.

---

## Data

```
s-expression = atom | pair(s-expression, s-expression)
```

Atoms are natural numbers (ℕ). Decidable equality. Ordering is a property of the domain but is not provided as a primitive.

The kernel reserves a finite prefix of ℕ, organized in four architectural layers:

**Layer 1 — Identities (fixed)**

| Number | Name | Role |
|--------|------|------|
| 0 | `KERNEL` | System identity — primordial persistent object |
| 1 | `EXTERNAL` | External world — sentinel, not an object |

**Layer 2 — Program operations (fixed)**

| Number | Name | Role |
|--------|------|------|
| 2 | `*` | Program: send |
| 3 | `?` | Program: recall |
| 4 | `FAIL` | Program: abort |
| 5 | `!` | Program: quote |

**Layer 3 — Dispatch tags (fixed)**

| Number | Name | Role |
|--------|------|------|
| 6 | `PAIR_TAG` | Pair closure tag |
| 7 | `EXTERNAL_TAG` | External target tag |

**Layer 4 — Built-in objects (parameterizable)**

| Number | Name | Role |
|--------|------|------|
| 8 | `HEAD` | Built-in |
| 9 | `TAIL` | Built-in |
| 10 | `PAIR` | Built-in |
| 11 | `EQUAL` | Built-in |
| 12 | `BRANCH` | Built-in |
| 13 | `INCREMENT` | Built-in |

Fixed atoms [0, 8) define system structure — identities, program operations, and dispatch tags. These cannot change without changing semantics. Built-in atoms [8, 8+|B|) are replaceable with any set satisfying the built-in constraints (see Built-in Objects). The current instantiation uses six built-ins (|B|=6).

Reserved range: [0, 8+|B|), currently [0, 14). The kernel is the primordial persistent object with identity 0. The external world sentinel is 1. User-created objects receive fresh identities outside the reserved range. Identity allocation is opaque to programs — programs must not rely on ordering, counting, or any structural relationship between identity values. The meta-level kernel may use any allocation scheme internally.

Atoms have three sources:

- **Reserved** — the kernel atoms [0, 8) and built-in atoms [8, 14) listed above.
- **Creation** — sending a program to the kernel (identity 0) creates a new persistent object and returns its identity.
- **Literals** — programs can embed any natural number.

These are the only sources. Every atom in the system originates from one of these three.

All programs, messages, responses, object identities, and predicates are s-expressions.

---

## Log

The fundamental structure. An append-only indexed sequence of s-expressions. Positions are numbered from 0. Represented as a pair-chain terminated by 0: a log with entries e0, e1, e2 is `[e0, [e1, [e2, 0]]]`. The terminator is not an entry — it is not addressable by position. The terminator 0 coincides with the kernel identity (KERNEL). These roles do not conflict — 0 as a terminator appears in the tail of the final pair (structural position), while 0 as kernel identity appears in semantic contexts (send targets, execution context).

The pair-chain is the semantic representation of logs. Persistent object histories are pair-chains, accessed at execution log position 3. Implementations may use any internal representation for ephemeral structures (execution logs, transaction buffers) provided they preserve indexed-access semantics.

---

## Programs

A program is an s-expression interpreted as a linked list. Five operations: push, quote, send, recall, or abort.

Four distinguished atoms: `*` (2, send), `?` (3, recall), `FAIL` (4, abort), and `!` (5, quote). Atoms 0 (KERNEL) and 1 (EXTERNAL) are identities, not program operations — `[0, k]` pushes the kernel identity; `[1, k]` pushes the external identity. Only atoms 2–5 trigger operational interpretation.

```
FAIL         abort — ⊥
atom         end — return log[-1]
[* k]        send log[-2] to log[-1], append result, continue k
[? i k]      recall — push log entry at position i, continue k
[! d k]      quote — push d onto log (never interpreted), continue k
[d k]        push d onto log, continue k
```

Position `i` is a natural number. Positions count from the start of the log:

- Position 0 = the program itself
- Position 1 = the message
- Position 2 = self (the current persistent object's identity)
- Position 3 = self's log (persistent log: linked list of `[caller, message]` entries, including pending)
- Position 4 = caller (the identity of whoever sent the current message)

A program is a sequence of values to push, punctuated by send and recall operations, terminated by any atom. Terminating with FAIL aborts the transaction; any other atom returns the top of the log.

Malformed program constructs abort the transaction: recall with a non-atom index, an index ≥ the current log length, or an ill-formed node (e.g. `[? atom]` where the tail is not a pair) all produce ⊥. Similarly for quote with an ill-formed node.

---

## Built-in Objects

The kernel is parameterized by a set B of built-in objects. Built-ins must satisfy three constraints: (1) **purity** — no persistent or external effects, (2) **determinism** — same input, same output, (3) **computational sufficiency** — together with program operations, expressive enough for general computation over S. The current instantiation uses six built-in objects:

Booleans use the structural atom/pair distinction. Atom = true, pair = false. No distinguished boolean values needed.

| Object | Input | Output |
|--------|-------|--------|
| HEAD (8) | `[a, b]` | `a` |
| TAIL (9) | `[a, b]` | `b` |
| PAIR (10) | `a` | closure: sending the closure `b` yields `[a, b]` |
| EQUAL (11) | `[a, b]` | `0` if structurally equal, `[a, b]` if not |
| BRANCH (12) | `[test, [x, [y, _]]]` | `x` if `test` is an atom, `y` if `test` is a pair |
| INCREMENT (13) | `n` (atom) | `n + 1` |

EQUAL compares s-expressions structurally:
- Two atoms are equal iff they are the same natural number.
- Two pairs are equal iff their heads are equal and their tails are equal (recursive).
- An atom and a pair are never equal.

S-expressions are finite, so structural comparison always terminates. EQUAL returns 0 for equality. For inequality, EQUAL returns its input — always a pair, so always false under the atom/pair boolean convention.

PAIR returns a closure `[PAIR_TAG, a]`. The kernel recognizes pair closures: `send([PAIR_TAG, a], b) = [a, b]`. PAIR_TAG is just a number (6) — pair closures are structurally indistinguishable from any pair whose head happens to equal 6. The PAIR/PAIR_TAG coupling is structural, not architectural — closures can be constructed directly.

BRANCH extracts three values: test = head, x = head of tail, y = head of tail of tail. Any structure beyond the third element is ignored. If the input lacks three nested pairs, BRANCH aborts. BRANCH is the sole discrimination primitive. It replaces both pair-testing and conditional selection by branching on the structural atom/pair distinction.

INCREMENT is the sole arithmetic primitive. All other arithmetic can be derived from increment, equality, and branching.

Malformed input to any built-in (HEAD of an atom, TAIL of an atom, EQUAL of an atom, BRANCH of a non-triple, INCREMENT of a pair) aborts the transaction.

All six built-in objects are pure — they compute a result from their input with no effects.

---

## Interpreter

```
run(log, FAIL)    = ⊥
run(log, atom)    = log[-1]
run(log, [* k])   = let result = send(log[-1], log[-2], log[2], log[3], log[4])
                     run(log.append(result), k)
run(log, [? i k]) = run(log.append(log[i]), k)
run(log, [! d k]) = run(log.append(d), k)    — d = head(tail), k = tail(tail)
run(log, [d k])   = run(log.append(d), k)    — d = head, k = tail
```

The log only grows: push, quote, and recall each append one entry; send appends the result. Since execution begins with five entries (positions 0–4), `log[-1]` and `log[-2]` are always defined at any program operation.

Quote and push have identical semantics — both append d and continue with k. The difference is extraction depth: `!` is consumed by the match, so d and k are one level deeper. This is what prevents d from being interpreted as a program operation.

⊥ is not a value. Any expression containing ⊥ evaluates to ⊥. ⊥ propagates through all enclosing computations to the top-level execute, which discards all pending effects.

Execution begins with `run([program, message, self, log, caller], program)`. Every program can recall its own code (position 0), its input (position 1), self (position 2), self's persistent log (position 3), and caller (position 4).

The execution context consists of three kernel-controlled values: self (position 2), log (position 3), and caller (position 4). Send to a persistent object switches context: self becomes the target, log becomes the target's log, caller becomes the old self. Send to an ephemeral program inherits the context unchanged. At the top level (via execute), self = 1 (EXTERNAL), log = 0, caller = 1 (EXTERNAL).

Position 3 provides read-your-writes within a transaction: it includes both the committed persistent log and any pending entries for the current object. Each send to a persistent object starts a new execution with an updated snapshot. Pending entries from completed prior invocations within the same transaction are visible. Entries from in-progress invocations are not (the pending entry is emitted after successful processing).

The execution log is scratch — always discarded after execution completes.

---

## Send

Cases checked in order; first match wins.

```
send(target, msg, self, log, caller) =
  match target with
  | n ∈ [8, 14)                    → builtin(n, msg)
  | [PAIR_TAG, a]                  → [a, msg]
  | [EXTERNAL_TAG, x]              → emit pending-external: [self, x, msg]; 0
  | KERNEL (0)                     → let id = allocate-fresh-identity()
                                      emit pending: [self, id] → kernel's log
                                      emit pending: [self, msg] → id's log (birth record)
                                      id
  | n is an allocated identity     → let result = run([objects(n).program, msg, n, n's log, self],
                                                       objects(n).program)
                                      emit pending: [self, msg] → n's log
                                      result
  | [_, _]                         → run([target, msg, self, log, caller], target)
  | _                              → ⊥
```

Send to built-in (atoms 8–13): the six built-in objects (HEAD, TAIL, PAIR, EQUAL, BRANCH, INCREMENT), all pure.

Send to pair closure `[6, a]`: returns `[a, msg]`. No effects. This is how PAIR closures work — PAIR captures a value, and sending to the closure completes the pair.

Send to external `[7, x]`: fire-and-forget. Queues a pending external entry `[self, x, msg]`; pending externals are dispatched only when the enclosing transaction commits and discarded on abort. The result returned to the sender is 0. This is a sentinel — programs should not use the return value as a send target. Responses from the external world are not tracked.

Send to kernel (0): object creation. The kernel allocates a fresh identity and emits two pending entries — a creation index `[self, new_id]` on the kernel's object registry, and a birth record `[self, msg]` as the first entry on the new object's log — then returns the new identity. The birth record gives the object authenticated knowledge of its creator and its own program. The creation index does not store the program (which lives in the object's own log).

Send to user object (allocated persistent identities other than kernel): run the target's program with `[prog, msg, n, n's log, self]` as the initial log — context switches: the target's self is n, its log is n's log, and its caller is the sender's self. The pending entry `[self, msg]` is emitted after successful processing, so re-entrant calls see only entries from completed prior invocations.

Pair closures and external targets are identified structurally, not by provenance. Any pair `[PAIR_TAG, a]` behaves as a closure; any pair `[EXTERNAL_TAG, x]` behaves as an external target. Programs can construct these directly. The tag atoms (6, 7) should not be used as the head of a pair unless closure or external send semantics are intended.

Send to program (any other pair): run the program with `[target, msg, self, log, caller]` as the initial log — the context (self, log, caller) is inherited unchanged. No persistent log effects. This is how user-defined functions work: a function is just a program used as a send target.

The interpreter's send call is `send(log[-1], log[-2], log[2], log[3], log[4])` — the send function receives the current context (self, log, caller) from positions 2–4. Pending entries record `[self, msg]`: the sender's self, which becomes the caller in the target's persistent log.

Abort (anything else): atom 1 (external identity), atoms 2–5 (program operations), atoms 6–7 (tags as bare atoms), and any unallocated atom are not valid send targets.

---

## Transaction

The kernel is the sole entry point. Two kinds of interaction cross the system boundary:

- **Transactions** (inbound): the external world submits `[program, input]` to the kernel. The kernel runs the program and returns the result.
- **External sends** (outbound): during execution, programs send to `[EXTERNAL_TAG, address]`. These are queued and dispatched only when the enclosing transaction commits.

The kernel logs both.

```
execute([program, input]) =
  match run([program, input, 1, 0, 1], program) with
  | ⊥      → record([program, input], ⊥, ε)
             return failure
  | result → commit all pending entries (in emission order)
             dispatch all pending external sends (in emission order)
             record([program, input], result, external sends)
             return result
```

The program runs unprivileged: self = 1 (EXTERNAL), log = 0, caller = 1 (EXTERNAL). The program can create objects (`send(0, prog)`), send to existing objects (`send(n, msg)`), and compute — but it cannot read the kernel's log or enumerate objects. The kernel's internal state is not exposed.

When an object examines its persistent log and sees caller = 1, it knows the message originated from the external world (or from a program running directly under execute).

Everything within one `execute` call is a single atomic transaction. Either all effects commit or none do.

Transactionality is the system's sole coordination primitive — the mechanism that couples objects' histories. Without it, each object's log is independently determined. With it, a sender can bundle sends to B and C such that B's entry existing *implies* C's entry existing — their histories are atomically coupled. The coupling is bidirectional: **positive** (the sender guarantees co-occurrence of entries across objects' logs) and **negative** (any receiver's FAIL destroys the entire bundle, including entries on objects it has no direct relationship with). This is what makes persistent objects a coordinated system rather than a collection of isolated journals.

The kernel maintains a **transaction log**: an append-only sequence recording every transaction submitted by the external world, regardless of outcome. Each entry contains the input `[program, input]`, the result (return value on success, ⊥ on abort), and the list of external sends dispatched on commit (empty on abort). The transaction log grows with every submission — including aborted transactions. It is not accessible to programs.

The transaction log is sufficient for deterministic replay: given the sequence of inputs, start from the empty state and re-execute each transaction in order. All persistent state, return values, and external sends are reproduced exactly. This requires that the kernel's internal operations — including identity allocation — are deterministic. The transaction log captures the sole source of non-determinism: the external world's choice of what to submit.

Five structures, five lifetimes:

| Structure | Contains | Lifetime |
|-----------|----------|----------|
| Execution log | `[program, message, self, log, caller, ...]` | Instant — always discarded |
| Pending entries | `[self, message]` per persistent object send | Transaction — committed on success, discarded on failure |
| Pending external sends | `[self, target, message]` per external send | Transaction — dispatched on success, discarded on failure |
| Persistent log (per object) | Birth record `[creator, program]` + successfully processed messages | Permanent |
| Transaction log | `[input, result, externals]` per transaction | Permanent — all transactions, including aborted |

---

## Information Flow

Two directions cross the system boundary:

**In (transactions).** The external world submits `[program, input]` to the kernel via `execute`. The program runs unprivileged (self = 1, log = 0, caller = 1) — it can create objects (send to kernel), interact with persistent objects (send to their identities), and compute (send to built-ins and programs), but it cannot read the kernel's internal state. The result is returned. This is the only way information enters the system.

**Out (external sends).** During execution, a program can send to `[EXTERNAL_TAG, address]`. These sends are queued and dispatched only when the transaction commits. The result returned to the program is 0 — the external world's response, if any, is not available. This is the only way information leaves the system.

Both directions are recorded in the transaction log, providing a complete audit trail of the system's external interface.

**Internal.** Within a transaction, information moves through send dispatch:

| Target | What happens | Effects |
|--------|-------------|---------|
| Built-in (8–13) | Pure computation | None |
| Closure `[6, a]` | Returns `[a, msg]` | None |
| External `[7, x]` | Queues outbound send | Pending external |
| Kernel (0) | Creates persistent object | Birth record on new object's log; creation index on object registry |
| Persistent (allocated) | Runs target's program | Pending entry in target's log |
| Program (pair) | Runs as ephemeral function | None |
| Other atom | Abort (⊥) | Transaction fails |

Object state is derived from persistent logs. A program accesses self's log at position 3. Each entry is `[caller, message]` — the identity of whoever sent the message, and the message itself. The first entry in every persistent object's log is a **birth record** `[creator, program]` — placed by the kernel at creation time, with authenticated creator identity. The kernel's object registry records each creation as `[creator, new_id]` — a creation index, not the program (which lives in the object's own log).

---

## Objects

An object is anything that can receive a message. Every s-expression is an object.

Two kinds, distinguished by individuation.

**Ephemeral** — the default.

```
e1 = e2  iff  ∀m. e1(m) = e2(m)
```

No identity beyond behavior. Every s-expression is an ephemeral object — sending it a message runs it as a program. A user-defined function is just a program (which must be a pair). The kernel intercepts certain shapes before program interpretation: built-in atoms (8–13), pair closures `[6, _]`, and external targets `[7, _]`. Sending to a non-built-in, non-persistent atom aborts the transaction.

Ephemeral objects are never created — every s-expression already is one.

**Persistent** — created by sending a program to the kernel.

```
o1 = o2  iff  id1 = id2      (regardless of behavior)
```

Each persistent object has an identity and a program. State is derived from the object's persistent log: the sequence of messages it has successfully processed, preceded by a birth record. The first entry in every object's log is the kernel-placed birth record `[creator, program]` — the creator's authenticated identity and the program. Subsequent entries are `[caller, message]` from successful sends. The persistent log is available to the object's program at execution log position 3 as a linked list of entries (committed + pending, chronological, 0-terminated). Behavior can depend on own history and calls to other objects.

Object creation is transactional — a new persistent object exists provisionally during the creating transaction (it can receive messages and accumulate pending log entries). It becomes permanent only when the transaction commits. If the transaction aborts, the object and its identity are rolled back.

From the program's perspective, send is a single uniform operation. The kernel determines how to handle it based on the target.

A program always runs with a context: self (position 2), log (position 3), and caller (position 4). Send to a persistent object switches context; send to an ephemeral program inherits it. At the top level (programs submitted via execute), self = 1 (EXTERNAL), log = 0, caller = 1 (EXTERNAL).

---

## The Kernel

**Meta-level kernel** — the interpreter implementation in a host language. It runs programs, manages the execution log, handles send dispatch, manages transactions, maintains persistent logs, and dispatches pending external sends on commit. This is not an object in the system — it is the substrate that implements the semantics defined above.

**Object-level kernel** — the persistent object with identity 0. It has two interfaces:

- **Execute** (from outside): receives `[program, input]`, runs the program unprivileged (self = 1, log = 0, caller = 1), commits on success, returns the result. This is the system's sole entry point.
- **Send** (from inside, during execution): receives a program, creates a new persistent object, returns its identity. This is the sole mechanism for object creation. The kernel does not validate the program — sending FAIL (atom 4) creates an object whose program is the bare FAIL atom; any subsequent send to it aborts the enclosing transaction.

The kernel allocates a fresh identity for each created object. The allocation scheme is deterministic but unspecified; identity values carry no information about system state.

The kernel maintains two logs. The **object registry** records every object creation as `[creator, new_id]` — a creation index sufficient for identity allocation. The program is not stored here; it lives in the object's own log as the birth record. The **transaction log** records every transaction submitted by the external world: input, result, and external sends dispatched. Both are internal to the meta-level kernel — user programs cannot read either directly.

The object-level kernel is the only persistent object not created by user action — it exists primordially.

---

## Jetting

The kernel may replace any sub-computation that produces no pending entries or pending external sends with any implementation that yields the same result.

The execution log is scratch — always discarded after execution. Within an execution, the log is read by send (log[-1] and log[-2]) and recall (any position). "Same result" means: at the point where the sub-computation ends, the values subsequent operations will read are the same.

This enables:

- **Dispatch-level**: replace `send(e1, m1)` with `send(e2, m2)` if `e1(m1) = e2(m2)`, for ephemeral send only. Persistent send is an observable event (logged in the receiver's history) and cannot be substituted.
- **Sequence-level**: collapse a series of pushes, recalls, and ephemeral sends into a single native operation.
- **Program-level**: replace an entire program (if it contains no persistent or external sends) with a native function.
- **Partial compilation**: within a program that mixes ephemeral and persistent sends, each pure segment between persistent/external sends can be independently compiled.

The execution log is a semantic specification, not an implementation requirement. A jet may use registers, a stack, or any representation — the log need not exist at runtime for pure sub-computations.

Jetting is the sole optimization mechanism. Arithmetic, data structure operations, log traversal, and common patterns are all jet candidates.

---

## Delegation

Recall + program send enable Self-style delegation. A program obtains a parent's code (embedded as a literal or retrieved via message) and sends to it. Because program send inherits the context unchanged:

- Recall position 2 returns self (the delegating object's identity)
- Recall position 3 accesses self's log (the delegating object's history)
- Recall position 4 returns caller (who sent the message to the delegating object)
- Recall position 0 returns the currently executing code (the parent's, during delegation)

The parent's code runs "as" the child. This is behavioral delegation — the parent's logic executes with the child's self, log, caller, and code visible.

Enabled patterns:

- **Delegation**: send to parent's code on slot miss — parent's methods see the child as self, with the original caller
- **Clone**: recall program (position 0) + send to kernel — new object with same program, fresh identity, log containing only its birth record
- **Clone with modification**: recall + transform + send to kernel — prototype-based object creation
- **Code change**: traverse log (position 3) + program send — the object's fixed program is a bootloader that traverses its log for the latest code entry and sends to it with the incoming message. To "change code," send the object a message depositing a new program. Code immutability is the default; mutability is opt-in by adopting this pattern.
- **Self-recursion**: recall position 0 + send — any program, including ephemeral functions, can send to its own code with a new message

Delegation chains compose: if the parent's code also delegates (to a grandparent), self, log, and caller remain the original child's throughout the chain.

---

## Summary

### Essential

One data type: s-expressions (natural numbers and pairs). One verb: send. Every s-expression is an object that can receive a message.

One boundary: the ephemeral/persistent distinction. Ephemeral objects are transparent (no identity, no history). Persistent objects have identity, an append-only authenticated log, and opaque internals.

State is history: a persistent object's state is derived from its interaction log, not stored as a mutable snapshot. Immutability, self-audit, and deterministic replay follow.

Transactional coupling: the sole coordination primitive. Bundles sends atomically — positive coupling guarantees co-occurrence of entries across objects' logs; negative coupling (FAIL) destroys the entire bundle. This is what makes persistent objects a coordinated system.

Information flows in via transactions, out via external sends. The kernel logs both directions, enabling deterministic replay.

### Instantiation choices

This document specifies one valid instantiation. The following are mechanism, not essence — replaceable without changing the essential semantics:

- **Instruction set**: push/quote/send/recall/fail on an execution log. Any model with send, context access (self, log, caller), abort, and computational sufficiency serves identically.
- **Built-in objects**: HEAD, TAIL, PAIR, EQUAL, BRANCH, INCREMENT. Any set satisfying purity, determinism, and computational sufficiency.
- **PAIR closure**: structural dispatch on `[PAIR_TAG, a]`. One way to implement a two-argument built-in.
- **Pair-chain encoding**: logs as `[e0, [e1, [e2, 0]]]`. Any indexed sequence representation preserves the semantics.
- **Atom numbering**: the specific reserved range [0, 14) and layer assignments.
- **Execution log**: the five-entry initial context `[program, message, self, log, caller]`. A semantic specification, not an implementation requirement.
- **Boolean convention**: atom = true, pair = false. An encoding choice.
