# Extensions

Possible extensions to [SYSTEM.md](SYSTEM.md) and their consequences.

---

## Asynchronous Messaging

The system as designed is fully synchronous — every send blocks until the target returns. Asynchronous messaging can be implemented on top without new primitives.

### Mechanism

A program sends to `[EXTERNAL_TAG, address]`, where `address` routes back to the system. This queues a pending external `[self, address, msg]`. On commit, the external world receives it and re-submits it as one or more new transactions targeting the intended recipient. From the system's perspective, each re-submission is just another inbound transaction — there is no special async primitive.

### What this gives you

- **Deferred execution**: the message is processed in a future transaction, not the current one.
- **Decoupled lifetimes**: the sender's transaction commits independently of the message being processed.
- **Fan-out**: the external world can split one outbound send into multiple inbound transactions.

### Tradeoffs vs. synchronous send

| Property | Synchronous (built-in) | Asynchronous (via external) |
|----------|----------------------|---------------------------|
| Atomicity | Same transaction — all or nothing | Separate transactions — sender commits independently |
| Response | Sender gets return value | No return value (fire-and-forget, result = 0) |
| Ordering | Deterministic (sender controls sequence) | External world controls delivery order |
| Logging | Entry in receiver's log within sender's tx | Entry in receiver's log in a separate tx |
| Caller identity | Sender's self (kernel-provided) | Depends on how external world re-submits |

### Caller identity at the boundary

The main subtlety is authentication. When the external world re-submits the message as a new transaction, the program runs with self = 0, caller = 0. The original sender's identity was recorded in the external send (`[self, address, msg]` — the self field is kernel-controlled), but this identity is not kernel-authenticated in the new transaction. The receiver sees caller = 0 (external origin), not the original sender.

Two options:

1. **Trust the message content.** The sender embeds its identity in `msg`. The receiver checks the claimed identity but cannot verify it cryptographically — the kernel does not authenticate across transaction boundaries. The external world becomes a trusted intermediary.

2. **External world re-authenticates.** The external world creates a persistent object that acts as a relay: it receives the async message and forwards it to the intended recipient. The recipient sees caller = relay's identity, and trusts the relay to faithfully represent the original sender. Authentication is delegated to the relay object and the external world's routing logic.

Neither option provides the same kernel-guaranteed caller identity that synchronous sends provide. Asynchronous messaging inherently crosses the system boundary twice (out then in), and the kernel's authentication guarantees do not span boundary crossings.

### Implication for the system model

Asynchronous messaging is not a kernel concern — it is an external world routing policy. The kernel provides the building blocks (external sends out, transactions in, deterministic replay of both) and the external world composes them. This is consistent with the system's design: the kernel is minimal, and higher-level patterns are built on top rather than built in.
