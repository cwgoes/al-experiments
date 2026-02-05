# Project Log

## Session 1 — 2026-02-04

### Accomplished
- Project initialized
- Reviewed AL roadmap and abstract machine design docs
- Refined design through iterative Q&A: event log, program model, object system, transactions
- Switched implementation language from Haskell to Chicken Scheme for simplicity
- Wrote formal mathematical model (README.md)
- Implemented core prototype (al.scm): EventLog, Event, Program free monad, transaction state, executor, derived operations — 13/13 tests passing
- Added `read-caller` operation for ownership/access control
- Designed bank application (BANK.md): notes, accounts, bank with UTXO-like transfers
- Implemented bank (bank.scm): 17/17 tests covering transfers with change, value conservation, access control, retirement finality
- Changed execution semantics: message appended to history after behavior returns (not before), eliminating need for `drop-last` workaround in behaviors
- Consistency pass across all files; all 30/30 tests passing

### Decisions
- **Language: Chicken Scheme** — simpler prototyping; closures replace typeclass parameterization
- **Objects as message histories** — `(id . behavior)`, state derived by folding over own history
- **Encapsulation** — objects can only read their own history; inter-object info via send/response only
- **Programs** — operations: send, read-history, read-self, read-caller, create, fail
- **Top-level programs** — sentinel identity, empty history, ephemeral to single transaction
- **EventLog** — pure append-only list; append/scan/get only; everything derived
- **Events** — one per transaction, containing net effects (created objects + delivered messages)
- **Transactions** — atomic commit, full rollback on fail, synchronous messaging, unbounded recursion
- **Message timing** — current message appended to history after behavior returns, not before; behaviors see state as of prior completed sends
- **Behaviors** — plain closures `(lambda (msg) ...)`; swappable for data structures later
- **Bank transfer model** — UTXO-like: retire input notes, mint new output notes for recipient and change

### Learnings
- **read-your-writes interaction with state derivation**: if messages are appended before behavior runs, behaviors see their own triggering message in history. This required a `drop-last` workaround. Resolved by appending after behavior returns — cleaner for behavior authors, eliminates a systematic footgun.
- **Self-messaging for state persistence**: the bank records account mappings by sending itself `(record ...)` messages. Works but is a workaround for lacking a native key-value store.

### Next
- Property-based / generative testing (SC-4 currently uses scenario tests only)
- Explore performance implications of O(history) state derivation
- Consider snapshotting / caching as optimization
