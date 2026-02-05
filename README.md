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
Beh = Msg → Program(Val)
```

A behavior is a function from a message to a program that returns a value.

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
Event = (C : ObjID ⇀ Beh,  D : ObjID → Msg*)
```

C maps created object IDs to behaviors. D maps object IDs to messages delivered during this transaction.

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
S = (L : EventLog,  C : ObjID ⇀ Beh,  D : ObjID → Msg*,  n : ℕ)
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
```

history(⊤, S) = [] always.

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
  let b = behavior(oid, S)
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

## Example: Bank

A bank application built on the object system demonstrating ownership, access control, and value conservation. See [BANK.md](BANK.md) for the formal model.

Three object types: **Bank** (singleton entry point), **Account** (per user, owned by bank), **Note** (denomination token, owned by account). Transfers use a UTXO-like pattern — input notes are retired and new notes minted for recipient and change. Implementation: [bank.scm](bank.scm).
