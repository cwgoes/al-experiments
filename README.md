# AL Experiments

Chicken Scheme prototype of the AL (Anoma-Level language) event-sourcing kernel and object system, intended to validate design decisions before the Elixir implementation. See [OBJECTIVE.md](OBJECTIVE.md) for success criteria and scope.

## Model

### Sets

| Symbol | Definition |
|--------|-----------|
| **ObjID** | Object identifiers (ℕ) |
| **Msg** | Messages |
| **Val** | Values (responses, return values) |
| **Err** | Errors |
| **⊤** | Sentinel top-level identity, ⊤ ∉ ObjID |

### Behaviors

```
Code = S-expression (data)
Beh  = Msg → Program(Val)
eval : Code → Beh
```

A behavior is a function from a message to a program that returns a value. Behaviors are represented as **Code** — quoted s-expressions (data) — which the executor interprets via `eval`. This makes behaviors inspectable, serializable, and mutable via `set-code` messages.

### Program

```
Program(A) = Return(a : A)
           | Send(oid : ObjID, m : Msg, k : Val → Program(A))
           | ReadHistory(k : Msg* → Program(A))
           | ReadSelf(k : ObjID → Program(A))
           | ReadCaller(k : (ObjID | ⊤ | ⊥) → Program(A))
           | Create(b : Beh, k : ObjID → Program(A))
           | Fail(err : Err)
```

### Event

A committed transaction record:

```
Event = (C : ObjID ⇀ Code,  D : ObjID → Msg*)
```

C maps created object IDs to Code (behavior data). D maps object IDs to messages delivered during this transaction.

### EventLog

A finite sequence L = ⟨e₁, ..., eₙ⟩. Event IDs are indices.

```
append(e, ⟨e₁,...,eₙ⟩) = (n+1, ⟨e₁,...,eₙ,e⟩)
scan(p, L)              = ⟨i | p(L[i])⟩
get(i, L)               = L[i] if i ≤ |L|, ⊥ otherwise
```

No other primitive operations.

### Transaction State

```
S = (L : EventLog,  C : ObjID ⇀ Code,  D : ObjID → Msg*,  n : ℕ)
```

- L — committed log (read-only during transaction)
- C — in-transaction created objects
- D — in-transaction delivered messages
- n — counter for fresh ID generation

Initial state:

```
S₀(L) = (L, ∅, λ_.[], fresh₀(L))
```

where fresh₀(L) is the first ID not in objects(L).

### Derived Operations

```
objects(L) = ⋃ᵢ dom(L[i].C)

exists?(oid, S) = oid ∈ dom(S.C) ∨ oid ∈ objects(S.L)

behavior(oid, S) =
  S.C(oid)        if oid ∈ dom(S.C)
  L[i].C(oid)     where i = min(scan(λe. oid ∈ dom(e.C), S.L))

history(oid, S) = committed(oid, S.L) ++ S.D(oid)
  where committed(oid, L) =
    concat[filter(λ(o,_). o = oid, L[i].D) | i ← 1..|L|]

current-code(oid, S) =
  fold(λ(msg, code). if msg = (set-code c) then c else code,
       behavior(oid, S),
       history(oid, S))
```

history(⊤, S) = [] always.

`current-code` scans the object's full history for `(set-code <code>)` messages, keeping the last one. Falls back to the creation code if no `set-code` found. This is a **convention**, not a core operation — the behavior must explicitly handle and accept `set-code` messages for them to appear in history.

### Evaluation

```
exec : Program(A) × ObjID × (ObjID | ⊤ | ⊥) × S → (A × S) | ⊥

exec(Return(a), ctx, caller, S) = (a, S)

exec(Fail(_), _, _, _) = ⊥

exec(ReadSelf(k), ctx, caller, S) = exec(k(ctx), ctx, caller, S)

exec(ReadCaller(k), ctx, caller, S) = exec(k(caller), ctx, caller, S)

exec(ReadHistory(k), ctx, caller, S) = exec(k(history(ctx, S)), ctx, caller, S)

exec(Create(b, k), ctx, caller, S) =
  let oid = S.n
  let S' = S{C := S.C[oid ↦ b], n := S.n + 1}
  exec(k(oid), ctx, caller, S')

exec(Send(oid, m, k), ctx, caller, S) =
  if ¬exists?(oid, S) then ⊥
  let code = current-code(oid, S)
  let b = eval(code)
  case exec(b(m), oid, ctx, S) of
    ⊥        → ⊥
    (v, S') → let S'' = S'{D := S'.D[oid ↦ S'.D(oid) ++ [m]]}
               exec(k(v), ctx, caller, S'')
```

In the Send rule:

1. Behavior executes without the current message in history
2. Message appended to D after behavior returns successfully
3. Context switches to target object (ctx becomes oid)
4. Caller for target is the sender (ctx of the caller)
5. State threads through — transitive effects of completed sends visible to continuation k

### Transaction Execution

```
run(P, L) =
  case exec(P, ⊤, ⊥, S₀(L)) of
    ⊥       → ⊥
    (a, S') → (a, append((S'.C, S'.D), L))
```

Top-level program runs as ⊤ (sentinel identity, no caller). On success, net effects committed as a single event. On failure, log unchanged.

### Properties

**P1 — Determinism.**

```
∀ L, P.  run(P, L) is uniquely determined by (P, L)
```

**P2 — Replay equivalence.**

```
∀ L, oid ∈ objects(L).  history(oid, S₀(L)) is determined by L
```

**P3 — Referential integrity.**

```
∀ P, L.  if exec encounters Send(oid, _, _)
         where ¬exists?(oid, S), then run(P, L) = ⊥
```

**P4 — Atomicity.**

```
run(P, L) = ⊥         ⟹  L unchanged
run(P, L) = (a, L')   ⟹  L' = append(e, L) for some single event e
```

**P5 — Encapsulation.**

```
ReadHistory in context ctx returns history(ctx, S)
```

No operation in Program accepts an ObjID and returns a history. Inter-object information flows only through Send/response.

### Behavior Mutation (set-code)

Objects are **immutable by default**. Behavior mutation is a convention, not a core mechanism:

1. `set-code` is a regular message `(set-code <code>)`. The behavior must handle it explicitly.
2. **Old code gates new code.** When `(set-code new-code)` arrives, the currently-running behavior decides whether to accept. The new code activates on the *next* message.
3. **Inspectable.** The handler can examine the proposed code `(cadr msg)` and reject it.
4. **Auditable.** Code changes are messages in history — visible and replayable.
5. **Read-your-writes.** A `set-code` accepted in a transaction takes effect for subsequent sends in the same transaction (via in-tx delivered messages in history).

Objects that don't handle `set-code` reject it (behavior falls to else → fail), preserving immutability.

## Meta-Object Protocol (MOP)

Classes, slots, and dynamic method dispatch built as **conventions on the existing kernel**. No changes to `al.scm`. Classes and instances are regular AL objects with specific behavior patterns. Implementation: [mop.scm](mop.scm).

### Class

An AL object with a class behavior (produced by `make-class-behavior`). Handles:

- `(define-slot name default)` — accept into history
- `(define-method name code)` — accept into history
- `(lookup method-name)` — scan history, delegate to superclass if not found
- `(get-all-slots)` — collect own + inherited slots
- `(instantiate (slot val) ...)` — create instance, initialize slots
- `(get-superclass)` — return superclass ID or `#f`

Superclass ID is baked in at class creation via quasiquote. Classes are not instances of metaclasses.

### Instance

An AL object with an instance behavior (produced by `make-instance-behavior`). Handles:

- `(_set-slot name value)` — **self or class only** (caller guard)
- `(_get-class)` — **self only** (caller guard)
- Any other message — dispatched through class via `mop-dispatch`

No public reserved names. All external messages route through method dispatch.

### Slot

A named value stored as `(_set-slot name value)` messages in instance history. Read via `mop-slot-value` which scans history (last-write-wins). Initialized during `instantiate` — class sends `_set-slot` for each slot with the provided init value or the class default.

### Method Dispatch

```
Instance receives msg
  → instance behavior sends (lookup method-name) to class
  → class returns method Code
  → instance does (eval method-code) to get a procedure
  → calls (procedure msg) to get a Program
  → executor runs Program in instance context
```

Methods run with `read-self` = instance, `read-history` = instance history, `read-caller` = whoever sent the original message. The class lookup is transparent.

### Inheritance

Single inheritance via superclass chain. `make-class-behavior` takes an optional superclass-id:

- **Method lookup**: class scans own history first; if not found, delegates `(lookup ...)` to superclass
- **Slot inheritance**: `get-all-slots` merges own slots over inherited slots (own overrides super)
- **`mop-super`**: method code calls `mop-super` to invoke the superclass version of an overridden method

### Convenience API

```scheme
(mop-define-class superclass-id slots methods k)
```

Creates a class, defines all slots and methods, then calls `k` with the class-id. Slots: `((name . default) ...)`. Methods: `((name . code) ...)`.

## Example: Bank

A bank application built on the object system demonstrating ownership, access control, and value conservation. See [BANK.md](BANK.md) for the formal model.

Three object types: **Bank** (singleton entry point), **Account** (per user, owned by bank), **Note** (denomination token, owned by account). Transfers use a UTXO-like pattern — input notes are retired and new notes minted for recipient and change. Implementation: [bank.scm](bank.scm).

### Bank with MOP

The same bank application rewritten using MOP classes and method dispatch. Same test scenarios, same invariants. Note, Account, and Bank become classes with slots and methods instead of hand-written behaviors. Implementation: [bank-mop.scm](bank-mop.scm).
