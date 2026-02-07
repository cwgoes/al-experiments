# Properties

Information flow control properties of [SYSTEM.md](SYSTEM.md).

---

## Entities

Four kinds of participant:

- **External world** — submits transactions, receives results and external sends.
- **Kernel** — the meta-level substrate (dispatch, context, logs, atomicity).
- **Sender (S)** — the currently executing program that initiates a send.
- **Receiver (R)** — the persistent object's program that processes it.

Ephemeral programs are not separate participants — they execute as the sender, with inherited context.

---

## Information flows

### Flows that exist

| Flow | From → To | What moves | Initiated by | Content controlled by | Preventable by |
|------|-----------|-----------|-------------|----------------------|---------------|
| Message delivery | S → R | msg | S (log[-2]) | S | R (abort — kills tx) |
| Target selection | S → Kernel | which object to invoke | S (log[-1]) | S | Nobody |
| Response | R → S | return value | Kernel (automatic) | R (program) | R (abort — kills tx) |
| Caller disclosure | S → R | S's self identity | Kernel (position 4) | Kernel | Nobody |
| Self-knowledge | Kernel → R | R's own identity | Kernel (position 2) | Kernel | Nobody |
| History access | Kernel → R | R's full log | Kernel (position 3) | Kernel (accumulated entries) | Nobody |
| Log recording | S+Kernel → R's log | `[caller, msg]` entry | Kernel (on R's success) | Caller field: Kernel. Msg field: S | R (abort — kills tx) |
| Object creation | S → Kernel | program for new object | S (send to 0) | S | Nobody |
| Birth record | Kernel → R (new) | `[creator, program]` as first log entry | Kernel (on creation) | Creator: Kernel. Program: S | Nobody |
| Identity return | Kernel → S | fresh opaque identity | Kernel | Kernel | Nobody |
| External outbound | S → External | `[self, x, msg]` | S (send to `[7, x]`) | x, msg: S. self field: Kernel | Kernel (discarded on abort) |
| External inbound | External → System | `[program, input]` | External | External | Nobody |
| Execute result | System → External | result value | Kernel (on commit) | Program | Kernel (suppressed on abort) |
| Delegation | S → ephemeral P | context (self, log, caller) | S (sends to pair) | Kernel (inherited unchanged) | Nobody |
| Tx log recording | Kernel → tx log | `[input, result, externals]` | Kernel (every submission) | Input: External. Result+externals: deterministic | Nobody — all transactions logged, including aborted |

### Flows that don't exist

| Blocked flow | Why |
|-------------|-----|
| R's log → S | No mechanism to read another object's history |
| R's program → S | No mechanism to read another object's program |
| Kernel logs → S | No mechanism to read the object registry or transaction log |
| Anonymous send (S → R without identity) | Kernel always sets caller — no opt-out |
| Silent receipt (R processes without logging) | Success = entry recorded. No off-the-record communication |
| Selective rejection (R refuses one send) | Only FAIL, which aborts the entire transaction |
| Identity forgery (S claims to be X) | Kernel controls position 4, not S |
| Log tampering (R edits own history) | Position 3 is read-only to programs |
| Target interception (X redirects S→R to S→X) | Dispatch is by identity, kernel-controlled |

### Control summary

| Entity | Controls | Cannot control |
|--------|----------|---------------|
| **Kernel** | Identity allocation, caller disclosure, history provision, log recording, context transitions, transaction atomicity, send dispatch, external dispatch timing, self-knowledge, transaction logging (both directions), deterministic replay | Message content, return values, which objects a program sends to, program logic |
| **Sender (S)** | Target selection, message content, whether to create objects, whether to send externally, delegation to ephemeral programs | Own identity, caller field in pending entries, whether send is logged, response content |
| **Receiver (R)** | Return value content, whether to abort (FAIL) | Who sends to it, caller identity, own history, whether successful processing is logged, selective rejection |
| **External** | What transactions to submit, transaction input | Internal dispatch, object state, identity allocation, whether result is returned (depends on abort/commit) |

### History coupling

Transactionality couples objects' histories. Without it, each object's log is independently determined — A sends to B, B's log grows, done. With it, a sender can bundle sends such that entries on different objects' logs atomically co-occur. Three forms:

**Positive coupling.** The sender bundles sends to B and C in one transaction. B's entry existing implies C's entry existing. The sender guarantees co-occurrence of entries across objects' logs — the only mechanism for coordinated state changes.

**Negative coupling.** Any receiver can FAIL, destroying the entire bundle — including entries on objects it has no direct relationship with. If A sends to B then to C and C aborts, B's entry is rolled back. This is not rejection (selective refusal doesn't exist); it is mutual destruction.

**Implicit information channel.** No object can read another's log. But transactional coupling creates a logical entailment: if B's log has entry E, and B knows the transaction pattern that produced E, B can infer properties of C's log without reading it. The co-occurrence guarantee leaks structural information about other objects' histories through the mere existence of one's own entries. Not a direct read — a deduction from the atomicity contract.

---

## What is an object?

### Objects are information-flow boundaries

The persistent object is the only boundary in the system. Everything else is transparent:

- Ephemeral programs inherit context — information flows through them as if they weren't there.
- Built-ins are parameterizable pure functions — any set satisfying purity, determinism, and computational sufficiency preserves all information flow properties. They create no boundary, maintain no state, and retain no memory.
- Closures and external targets are structural dispatch — mechanism, not boundary.

The kernel enforces the boundary:
- **Inside → outside**: invisible. No one can read an object's log or program.
- **Outside → inside**: mediated. Every crossing is authenticated (caller identity), logged (`[caller, msg]` entry), and bilateral (sender controls message, receiver controls response).

The system has exactly two kinds of boundary: the **system boundary** (kernel, between external and internal) and **object boundaries** (between persistent objects). Nothing else creates a boundary.

Both boundaries have audit trails. Object boundaries are audited by persistent logs (`[caller, msg]` entries, self-auditable). The system boundary is audited by the transaction log (`[input, result, externals]` entries, recording every inbound transaction and its outbound external sends). The transaction log records all submissions — including aborted transactions — and is sufficient for deterministic replay.

### Objects are asymmetric audit points

The log records incoming interactions only: `[caller, msg]`. The first entry is the birth record `[creator, program]`, placed by the kernel at creation time — the object knows who created it and what program it was given. Subsequent entries record messages received. Not responses. Not outgoing sends. Three asymmetries:

**Receiver records, sender doesn't.** When A sends to B, B's log gets `[A, msg]`. A's log gets nothing. If A wants to remember that it sent to B, A must arrange that indirectly — there is no automatic record of outgoing behavior. A's outgoing sends exist only in the targets' logs.

**Provenance is recorded, response is not.** B's log says "A sent msg" but not "B returned x." The response is computable (re-run B's program on the recorded input with B's history at that point), but not stored. The log is a record of what was asked, not what was answered.

**Self-auditable, not externally auditable.** B can read its own log (position 3) and make decisions based on its complete interaction history with authenticated provenance. No one else can read B's log. Accountability exists — but only the object itself can verify it.

**System boundary is fully auditable.** The transaction log records every inbound transaction (including aborted) and every outbound external send dispatched on commit. Unlike object logs (self-auditable only), the transaction log is a kernel-level record available for external verification and deterministic replay.

An object's log answers: "who created me, with what program, and who asked me what, in what order?" It does not answer: "what did I do about it?" or "what did I tell them?" The transaction log answers: "what entered the system and what left it?"

### Objects are principals with identity-as-capability

Access control in this system is not preventive — there are no permissions, no ACLs, no capability tokens. Instead:

**Knowing an identity is the capability to send.** Identities are opaque atoms. They cannot be guessed (allocation is opaque). They are learned through interaction (someone returns or embeds an identity in a message). Once known, an identity grants unconditional, irrevocable, non-attenuable ability to send.

The only controls are:

| Control | Mechanism | Who holds it | Limitation |
|---------|-----------|-------------|------------|
| **Secrecy** | Don't reveal identity | Whoever knows it | Once leaked, irrevocable |
| **Inspection** | Check caller (position 4) | Receiver | Post-hoc, not pre-emptive |
| **Veto** | FAIL | Receiver | Nuclear — kills entire transaction |
| **Gating** | Return identity or don't | Any object | Controls who learns about whom |

No object can say "A may send to me but B may not" without aborting when B tries. And aborting destroys all work in the transaction — it is not rejection, it is mutual destruction.

### Cooperative fault tolerance

The receiver's veto (FAIL) is nuclear — it kills the entire transaction, including the sender's accumulated work. But the receiver can voluntarily provide a "will-this-succeed" interface: handle a check message (e.g. `[CHECK, real_msg]`) by running the same logic as for `real_msg` but returning a yes/no answer instead of FAILing. The sender queries first, then decides whether to send the real message.

This works because the receiver's program has everything it needs: own history (position 3), caller identity (position 4), and the message. Within a single transaction the check is reliable — the sender controls the sequence of sends, so nothing changes the receiver's state between the check and the real send.

The check is a real send — it is logged in the receiver's log as `[caller, check_msg]`, the receiver sees who is probing and can track it, and the receiver controls whether to offer the interface at all. This preserves all three object properties (boundary, audit, receiver sovereignty).

A hypothetical TRY primitive (catch failures within a transaction) would provide the same fault tolerance unilaterally — the sender catches the receiver's FAIL without the receiver's cooperation, and the failed attempt leaves no trace. This would eliminate receiver sovereignty: the receiver's only control mechanism (FAIL) would be defused, and traceless probing would become possible. The system as designed supports cooperative fault tolerance without such a primitive, keeping the choice with the receiver.

### Synthesis

An object is a persistent, authenticated, self-auditing, opaque information boundary:

- **Persistent** — accumulates an immutable interaction history.
- **Authenticated** — every incoming message has kernel-verified provenance.
- **Self-auditing** — complete access to own history; no one else has it.
- **Opaque** — internal state (log, program) invisible from outside.

The system's information flow control is structurally minimal. There are no access control lists, no dynamic permissions, no revocation, no attenuation, no selective rejection. What there is: unforgeable identity, mandatory authenticated logging, and all-or-nothing abort. Objects control information flow through what they return and which identities they reveal — not through what they accept.
