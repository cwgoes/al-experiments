# Append-Only Self: A Mathematical Model

A variant of the Self programming language where mutation is replaced by append-only history. Objects are their histories; state is derived by folding.

---

## Domains

```
Id          — countably infinite set of object identities
Name        — set of slot names
Flags       = 𝒫({parent, method, assignable})
T           — totally ordered set of timestamps (e.g., ℕ)
```

## Events

An event records one message reception:

```
Event = {
    msg   : Name
    args  : Id*
    time  : T
    body  : EventBody
}

EventBody =
    | AddSlot(name: Name, value: Id, flags: Flags)
    | RemoveSlot(name: Name)
    | Assign(name: Name, value: Id)
    | Return(value: Id)
    | Effect(tag: Name, input: Id, output: Id)
```

## Objects

An object is an identity paired with a history:

```
Object = Id × History
History = Event*                — finite sequence, append-only
```

## World

```
W : Id ⇀ History               — partial function from ids to histories
```

The world is the collection of all object histories.

## Derived State

The slot-map at time t is computed by folding:

```
Slot = Id × Flags
SlotMap = Name ⇀ Slot

state : History × T → SlotMap

state(⟨⟩, t) = ∅

state(H ++ ⟨e⟩, t) =
    if e.time > t then state(H, t)
    else case e.body of
        | AddSlot(n, v, f)  → state(H, t)[n ↦ (v, f)]
        | RemoveSlot(n)     → state(H, t) \ {n}
        | Assign(n, v)      → let (_, f) = state(H, t)(n)
                              in state(H, t)[n ↦ (v, f)]
        | Return(_)         → state(H, t)
        | Effect(_, _, _)   → state(H, t)
```

## Lookup

```
lookup : W × Id × Name × T → 𝒫(Id × Slot)

lookup(W, o, m, t) =
    let s = state(W(o), t)
    if m ∈ dom(s):
        {(o, s(m))}
    else:
        ⋃ { lookup(W, p, m, t) | (n, (p, f)) ∈ s, parent ∈ f }
```

Lookup returns a set. Execution requires |result| = 1.

## Send

```
send : W × Id × Name × Id* × T → W × Id × T

send(W, receiver, msg, args, t) =
    let results = lookup(W, receiver, msg, t)
    require |results| = 1
    let (holder, (value, flags)) = the unique element

    if method ∈ flags:
        let t' = t + 1
        let (W', result, t'') = activate(W, receiver, holder, value, args, t')
        let e = {msg, args, time: t, body: Return(result)}
        (W'[receiver ↦ W(receiver) ++ ⟨e⟩], result, t'')

    else if args = []:                          — read
        (W, value, t)

    else if args = [v] ∧ assignable ∈ flags:    — write
        let e = {msg, args, time: t, body: Assign(msg, v)}
        (W[receiver ↦ W(receiver) ++ ⟨e⟩], v, t + 1)
```

## Activate

Method activation creates a new activation object and evaluates the body:

```
activate : W × Id × Id × Id × Id* × T → W × Id × T

activate(W, receiver, holder, methodObj, args, t) =
    let act = fresh(W)
    let W₁ = W[act ↦ ⟨⟩]

    — add self slot
    let e_self = {msg: '_init', args: [], time: t,
                  body: AddSlot('self', receiver, ∅)}
    let W₂ = W₁[act ↦ ⟨e_self⟩]

    — add argument slots (arg₀, arg₁, ...)
    let W₃ = fold (λ W' i a →
        let e = {msg: '_init', args: [], time: t,
                 body: AddSlot('arg' ++ toString(i), a, ∅)}
        W'[act ↦ W'(act) ++ ⟨e⟩]
    ) W₂ (enumerate args)

    — add parent slot pointing to method's lexical scope
    let e_parent = {msg: '_init', args: [], time: t,
                    body: AddSlot('lexical', methodObj, {parent})}
    let W₄ = W₃[act ↦ W₃(act) ++ ⟨e_parent⟩]

    eval(W₄, act, code(methodObj), t + 1)
```

Note: `self` is bound to `receiver`, not `holder`. This is receiver-preserving self-binding.

## Eval

```
eval : W × Id × Expr × T → W × Id × T

Expr =
    | Literal(id: Id)
    | Name(n: Name)
    | Send(receiver: Expr, msg: Name, args: Expr*)

eval(W, act, expr, t) = case expr of
    | Literal(id) →
        (W, id, t)

    | Name(n) →
        send(W, act, n, [], t)

    | Send(r, m, as) →
        let (W₁, r', t₁) = eval(W, act, r, t)
        let (W₂, as', t₂) = evalList(W₁, act, as, t₁)
        send(W₂, r', m, as', t₂)
```

## Primitives

```
Primitive : Name → (W × Id × Id* × T → W × Id × T)

primitives = {
    '_Fresh'     ↦ λ(W, _, _, t) → let id = fresh(W) in (W[id ↦ ⟨⟩], id, t+1)
    '_Eq'        ↦ λ(W, r, [a], t) → (W, r = a, t)
    '_Succ'      ↦ λ(W, r, [], t) → (W, r + 1, t)
    '_History'   ↦ λ(W, r, [], t) → (W, W(r), t)
    '_StateAt'   ↦ λ(W, r, [t'], t) → (W, state(W(r), t'), t)
    '_Perform'   ↦ λ(W, r, [tag, input], t) →
                     let output = doEffect(tag, input)    — external
                     let e = {msg: '_Perform', args: [tag, input], time: t,
                              body: Effect(tag, input, output)}
                     (W[r ↦ W(r) ++ ⟨e⟩], output, t+1)
}
```

## Clone (Derived)

Clone is not primitive; it's history-forking:

```
clone : W × Id × T → W × Id × T

clone(W, o, t) =
    let o' = fresh(W)
    let H' = W(o)|≤t                           — prefix up to t
    (W[o' ↦ H'], o', t + 1)
```

The clone shares history with the original up to time t. Future events diverge.

## Program

```
Program = W × Id × Name × Id*

run : Program → W × Id

run(W₀, entry, msg, args) =
    let (W_final, result, _) = send(W₀, entry, msg, args, 0)
    (W_final, result)
```

A program is an initial world, an entry object, and an initial message.

## Replay

Because histories are append-only, any past state is recoverable:

```
replay : W × T → W

replay(W, t) = { id ↦ W(id)|≤t | id ∈ dom(W) }
```

`replay(W, t)` gives the world as it was at time t.

---

## Summary

| Component | Definition |
|-----------|------------|
| Object | `Id × Event*` |
| State | `fold : Event* × T → SlotMap` |
| Lookup | Delegation over derived state |
| Send | Lookup + activate/read/write + append event |
| Self-binding | `self = receiver` in activation |
| Primitives | `_Fresh`, `_Eq`, `_Succ`, `_History`, `_StateAt`, `_Perform` |
| Clone | Fork history prefix |
| Time travel | Truncate histories to time t |

---

## Key Properties

**Immutability:** Objects never change. "Mutation" appends an event; the derived state changes.

**Time travel:** Any historical state is recoverable via `replay(W, t)`.

**Receiver-preserving self-binding:** When a method is found via delegation, `self` binds to the original receiver, not the object where the method was found. This is what makes delegation different from code sharing.

**Minimal primitives:** Six primitives suffice:
- `_Fresh` — create new identity
- `_Eq` — identity comparison
- `_Succ` — arithmetic bootstrap
- `_History` — read own history
- `_StateAt` — derived state at time
- `_Perform` — external effects with logging

**The deep insight:** The entire mutable object system is bootstrapped from immutable history plus a fold function.
