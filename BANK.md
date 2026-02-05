# Bank System Model

Example application built on the AL object system. See [README.md](README.md) for the underlying model. Behaviors are Code (quoted s-expressions), evaluated by the executor via `eval`. All bank object types are immutable by default (none handle `set-code`).

## Object Types

```
Bank β        (singleton, entry point)
Account a     (one per user, owned by bank)
Note n        (denomination token, owned by account)
```

## Derived State

Given log L:

```
denom(n)        = initial denomination (fixed at creation)
owner(n, L)     = last (set-owner target) in history(n), or initial-owner if none
retired?(n, L)  = (retire) ∈ history(n)
notes(a, L)     = {n | (add-note n) ∈ history(a)} \ {n | (remove-note n) ∈ history(a)}
accts(β, L)     = {name ↦ id | (record account-created name id) ∈ history(β)}
```

## Value Functions

```
value(a, L)       = Σ {denom(n) | n ∈ notes(a, L)}
total-value(L)    = Σ {denom(n) | n ∈ Notes(L) ∧ ¬retired?(n, L)}
```

## Operations

Each operation is a single transaction transforming L to L'.

### Mint(denom, account-name)

```
Pre:  account-name ∈ dom(accts(β, L))
Post: ∃ fresh n.  denom(n) = denom
                  ∧ n ∈ notes(accts(β, L)(account-name), L')
      total-value(L') = total-value(L) + denom
```

### Balance(account-name)

```
Pre:  account-name ∈ dom(accts(β, L))
Post: returns value(accts(β, L)(account-name), L)
```

### Transfer(from-name, to-name, amount)

```
Pre:  from-name, to-name ∈ dom(accts(β, L))
      value(from, L) ≥ amount
      amount > 0

Let from = accts(β, L)(from-name)
    to   = accts(β, L)(to-name)
    spent = {n₁, ..., nₖ} ⊆ notes(from, L)  such that Σ denom(nᵢ) ≥ amount
    change = Σ denom(nᵢ) - amount

Post: ∀ nᵢ ∈ spent.  retired?(nᵢ, L')
      ∃ fresh n_to.   denom(n_to) = amount ∧ n_to ∈ notes(to, L')
      change > 0  ⟹  ∃ fresh n_ch.  denom(n_ch) = change ∧ n_ch ∈ notes(from, L')
      change = 0  ⟹  no change note created
      value(from, L') = value(from, L) - amount
      value(to, L')   = value(to, L) + amount
      total-value(L') = total-value(L)
```

The from-account retires its own notes directly (authorized as owner). No intermediate ownership transfer.

## Transfer Flow

```
Bank receives (transfer "Alice" "Bob" 7):
  1. Look up Alice (from-id), Bob (to-id)
  2. Send (spend 7) to Alice's account
     a. Alice finds notes totaling ≥ 7
     b. Alice retires selected notes (authorized as owner)
     c. Alice returns (total-spent, spent-note-ids)
  3. Send (remove-note id) to Alice for each spent note
  4. Create new 7-note owned by Bob
  5. Send (add-note new-note-id) to Bob
  6. If change > 0: create change-note owned by Alice,
     send (add-note change-note-id) to Alice
```

## State Recording

The bank uses self-messaging to persist state: after creating an account, it sends itself `(record account-created name id)`. This re-enters the bank's behavior (handled trivially), and the record message appears in the bank's history for later lookup.

## Invariants

**I1 — Value conservation.** Transfer preserves total value:
```
total-value(L') = total-value(L)
```
Only Mint changes total value.

**I2 — Ownership-tracking consistency.** Every non-retired note is tracked by exactly its owner:
```
∀ n.  ¬retired?(n, L)  ⟹  (owner(n, L) = a  ⟺  n ∈ notes(a, L))
```

**I3 — Single ownership.** No note appears in two accounts:
```
∀ a₁ ≠ a₂.  notes(a₁, L) ∩ notes(a₂, L) = ∅
```

**I4 — Retirement finality.** Retired notes accept no further messages:
```
retired?(n, L)  ⟹  no successful transaction on L delivers a message to n
```

**I5 — Non-negative balances.**
```
∀ a.  value(a, L) ≥ 0
```

**I6 — Sufficient funds.** Transfer fails if insufficient balance:
```
value(from, L) < amount  ⟹  Transfer(from, to, amount) on L = ⊥
```

**I7 — Access control.** Enforced by `read-caller`:
```
Account a only processes messages from bank(a)
Note n only processes (get-value), (set-owner), (retire) from owner(n, L)
(get-owner) is unauthenticated (read-only)
```
