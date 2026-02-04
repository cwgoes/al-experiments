# AL Experiments

## Objective

Experimental prototypes exploring the design space of AL (Anoma-Level language) — Anoma's programming language and abstract machine. The focus is on building working prototypes of core AL components to validate design decisions and discover implementation trade-offs.

Key areas from the AL design docs:
- **Event-sourcing kernel** — append-only event log as single source of truth
- **Relational object model** — objects with classes, slots, methods hydrated from event log
- **Abstract machine** — Elixir/BEAM-based execution with transaction semantics
- **Compiler pipeline** — Elixir → BEAM Bytecode → RISC0 C
- **Resource machine integration** — cryptographic enforcement of validity rules

## Success Criteria

### SC-1: Event-sourcing kernel prototype
**Status:** Pending
**Files:** TBD
**Verification:** Prototype demonstrates append-only event log with deterministic replay

### SC-2: Object model prototype
**Status:** Pending
**Files:** TBD
**Verification:** Prototype demonstrates object hydration from event log with class/slot/method semantics

### SC-3: Transaction semantics prototype
**Status:** Pending
**Files:** TBD
**Verification:** Prototype demonstrates atomic read-compute-append transaction model

*Criteria are exploratory and will be refined as experiments progress.*

## Scope

**In scope:**
- Prototype implementations of AL components
- Design space exploration and trade-off analysis
- Benchmarking alternative approaches

**Out of scope:**
- Production-ready implementation
- Full resource machine integration
- Cryptographic components (ZK proofs, etc.)

## Dependencies
- Elixir/BEAM runtime
- Reference: [AL Roadmap](https://forum.anoma.net/t/a-roadmap-for-al/2562)
- Reference: [AL Abstract Machine Design](https://forum.anoma.net/t/al-design-doc-drafting-the-abstract-machine-for-elixir/2581)
