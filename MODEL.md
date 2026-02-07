# Model

Minimal mathematical semantics of [SYSTEM.md](SYSTEM.md).

This formalization concretizes both essential semantics (data domain, send dispatch, ephemeral/persistent distinction, state-as-history, transactional coupling) and instantiation choices (pair-chain encoding, sequential identity allocation, instruction set, built-in set). The essential semantics survive replacement of the instantiation choices; see SYSTEM.md's Summary for the distinction.

---

## Data

```
S  =  ℕ  +  S × S
```

The domain of all objects. Every s-expression is an object — it can receive a message via send.

Write `n` for atoms, `[a, b]` for pairs. `⊥ ∉ S`; any expression containing `⊥` evaluates to `⊥`.

**Structural equality** (used by the EQUAL built-in object):

```
n ≡ m          ⟺  n = m
[a,b] ≡ [c,d]  ⟺  a ≡ c ∧ b ≡ d
n ≢ [a,b]
```

**Pair-chain encoding** (persistent object history → s-expression at position 3):

```
⌈ε⌉            =  0
⌈(a, b) · t⌉  =  [[a, b], ⌈t⌉]
```

---

## State

```
K ∈ (ℕ × S × S)*
```

The global persistent state — all persistent object histories in a single append-only sequence. Each entry `(n, c, m)` records that persistent object `n` received message `m` from caller `c`. Entries where `n = 0` are sends to the kernel object (object creations); all others are message deliveries to user persistent objects.

**Derived operations** (projections onto individual persistent objects):

```
log(n, K)      =  [(c, m) | (n, c, m) ∈ K]          -- persistent object n's history
exists(n, K)   =  n ≥ 14  ∧  (n − 14) < |log(0, K)|  -- n is an allocated persistent identity
program(n, K)  =  π₂(log(n, K)[0])                   -- persistent object n's program
                                                        (from the birth record: first entry
                                                         in n's own log)
```

Note: `exists` and `program` use a concrete sequential allocation scheme (identities 14, 15, ...). SYSTEM.md declares allocation opaque to programs — this is one valid instantiation.

**Transaction effects** (accumulated during execution):

```
Δ ∈ (ℕ × S × S)*        pending entries on persistent objects' logs
Ξ ∈ (S × S × S)*        pending external sends (crossing the system boundary)
```

Read-your-writes: all lookups during a transaction use `K++Δ` — each persistent object sees its committed history plus pending entries from completed prior invocations.

**Transaction log** (system-level boundary record):

```
T ∈ (S × (S + {⊥}) × (S × S × S)*)*
```

Each entry `(tx, v, Ξ)` records a submitted transaction `tx`, its result `v` (or ⊥ on abort), and the external sends `Ξ` dispatched on commit (empty on abort).

---

## Interpreter

`run : S* × S × K × Δ × Ξ  →  (S × Δ × Ξ) + {⊥}`

Takes: execution log, program (the object being interpreted), global state, pending effects.
Returns: result value + updated effects, or ⊥ (abort).

```
run(L, 4, K, Δ, Ξ)            =  ⊥                          -- FAIL: abort the transaction

run(L, n, K, Δ, Ξ)            =  (L[|L|−1], Δ, Ξ)          -- bare atom (not FAIL): terminate,
                                                   n ∈ ℕ\{4}    return top of log

run(L, [2, k], K, Δ, Ξ)                                      -- SEND: send log[-2] (message)
  = let (v, Δ′, Ξ′) = send(L[|L|−1], L[|L|−2],                 to log[-1] (target object),
                             L[2], L[3], L[4], K, Δ, Ξ)         with context (self, log, caller)
    in run(L·v, k, K, Δ′, Ξ′)                                   from positions 2–4

run(L, [3, [i, k]], K, Δ, Ξ)  =  run(L·L[i], k, K, Δ, Ξ)  -- RECALL: push log entry i
                                                   i ∈ ℕ, i < |L|
                               =  ⊥                          -- out of bounds: abort
                                                   otherwise

run(L, [3, _], K, Δ, Ξ)       =  ⊥                          -- malformed recall: abort

run(L, [5, [d, k]], K, Δ, Ξ)  =  run(L·d, k, K, Δ, Ξ)     -- QUOTE: push d as data
                                                                 (never interpreted as opcode)

run(L, [5, _], K, Δ, Ξ)       =  ⊥                          -- malformed quote: abort

run(L, [d, k], K, Δ, Ξ)       =  run(L·d, k, K, Δ, Ξ)     -- PUSH: push d onto log
```

---

## Send

`send : S × S × S × S × S × K × Δ × Ξ  →  (S × Δ × Ξ) + {⊥}`

`send(target, msg, self, log, caller, K, Δ, Ξ)` — send `msg` to target object. `self`, `log`, `caller` are the execution context (positions 2, 3, 4 of the invoking execution log). `K, Δ, Ξ` are threaded global state.

Cases in order; first match wins.

```
send(n, m, s, ℓ, c, K, Δ, Ξ)     where n ∈ {8,…,13}          -- BUILT-IN OBJECT
  = (builtin(n, m), Δ, Ξ)                                      HEAD, TAIL, PAIR, EQUAL,
                                                                 BRANCH, INCREMENT.
                                                                 Pure: no effect on Δ or Ξ.

send([6, a], m, s, ℓ, c, K, Δ, Ξ)                           -- PAIR CLOSURE (ephemeral object)
  = ([a, m], Δ, Ξ)                                              Completes the pair: [a, m].
                                                                 Pure.

send([7, x], m, s, ℓ, c, K, Δ, Ξ)                           -- EXTERNAL TARGET (ephemeral object)
  = (0, Δ, Ξ·(s, x, m))                                        Fire-and-forget. Appends to Ξ.
                                                                 Returns 0 to sender.

send(0, m, s, ℓ, c, K, Δ, Ξ)                                -- KERNEL OBJECT (object creation)
  = let id = 14 + |log(0, K++Δ)|                               Allocates fresh persistent identity.
    in (id, Δ·(0, s, id)·(id, s, m), Ξ)                       Two pending entries:
                                                                 [self, new_id] on kernel's log,
                                                                 [self, program] on object's log
                                                                 (birth record).

send(n, m, s, ℓ, c, K, Δ, Ξ)     where n ∈ ℕ,               -- PERSISTENT OBJECT (user-created)
                                    exists(n, K++Δ)              Context switch: target's self = n,
  = let  p = program(n, K++Δ)                                   log = h, caller = s (old self).
         h = ⌈log(n, K++Δ)⌉                                     Pending entry records [self, msg]
         (v, Δ′, Ξ′) = run([p, m, n, h, s], p, K, Δ, Ξ)       on target's log.
    in (v, Δ′·(n, s, m), Ξ′)

send(t, m, s, ℓ, c, K, Δ, Ξ)     where t = [_, _]            -- PROGRAM (ephemeral object as function)
  = run([t, m, s, ℓ, c], t, K, Δ, Ξ)                           Context inherited unchanged:
                                                                 self (s), log (ℓ), caller (c).
                                                                 No persistent effects.

send(_, _, _, _, _, _, _, _)                                   -- INVALID TARGET — abort
  = ⊥                                                            Atoms 1, 2–5, 6–7, unallocated.
```

---

## Built-ins

`builtin : ℕ × S  →  S + {⊥}`

Six built-in objects. All pure — no effects on Δ or Ξ.

```
builtin(8, [a, b])              =  a                          -- HEAD object
builtin(9, [a, b])              =  b                          -- TAIL object
builtin(10, m)                  =  [6, m]                     -- PAIR object (returns closure)
builtin(11, [a, b])             =  0  if a ≡ b;              -- EQUAL object (structural)
                                    [a, b]  otherwise
builtin(12, [t, [x, [y, _]]])  =  x  if t ∈ ℕ;              -- BRANCH object (atom/pair)
                                    y  if t ∈ S×S
builtin(13, n)      where n ∈ ℕ =  n + 1                     -- INCREMENT object
builtin(_, _)                   =  ⊥                          -- malformed input: abort
```

---

## Transaction

```
execute(K, [p, i])  =                                         -- Kernel object's EXECUTE interface.
  match run([p, i, 1, 0, 1], p, K, ε, ε) with                  Program p runs unprivileged:
  | ⊥          → (⊥, K, ε)                                    self = 1 (EXTERNAL), log = 0,
  | (v, Δ, Ξ) → (v, K++Δ, Ξ)                                 caller = 1 (EXTERNAL).
                                                                Success: pending entries commit
execute(K, _)  =  (⊥, K, ε)                                   (K extended by Δ in emission order),
                                                                externals dispatched (Ξ).
                                                                Abort: K unchanged, no externals.
```

---

## System

```
K₀ = ε                                                        -- Initial state: no persistent objects
T₀ = ε                                                          except the kernel object (identity 0,
                                                                 primordial, not in K).
(v_i, K_i, Ξ_i)  =  execute(K_{i−1}, tx_i)
T_i               =  T_{i−1} · (tx_i, v_i, Ξ_i)              -- Transaction log: input, result,
                                       for i = 1, 2, …           and external sends for every
                                                                 transaction (including aborted).
                                                                 Sequential transaction processing.

Replay:  given (tx_1, tx_2, …) extracted from T,               -- The transaction log captures the sole
         re-executing from K₀ reproduces the                      source of non-determinism.
         same (v_i, K_i, Ξ_i) sequence.                          Deterministic replay requires
                                                                  deterministic identity allocation.
```
