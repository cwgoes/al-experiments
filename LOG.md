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

## Session 2 — 2026-02-05

### Accomplished
- Replaced closure-based behaviors with Code (quoted s-expressions)
- Added `current-code` derived operation: scans history for `(set-code <code>)`, falls back to creation code
- Changed executor Send case: `eval(current-code(oid, S))` instead of directly calling closure
- Converted all al.scm test behaviors (9 behaviors) from closures to quoted/quasiquoted s-exprs
- Converted all bank.scm behavior constructors (make-note-behavior, make-account-behavior, bank-behavior) to return Code
- Added 6 new set-code tests: behavior mutation, immutability-by-default, owner-controlled upgrade, unauthorized upgrade rejection, code inspection, read-your-writes
- All 36/36 tests passing (19 core + 17 bank)
- Updated formal model in README.md: Beh→Code, eval, current-code, Send rule, set-code semantics
- Updated BANK.md, OBJECTIVE.md

### Decisions
- **Behaviors as Code** — quoted s-expressions `'(lambda ...)` instead of closures; executor evals
- **set-code is a convention** — the executor scans history via `current-code`; behaviors handle `(set-code <code>)` as regular messages
- **Immutable by default** — objects that don't handle set-code reject it (falls to else → fail)
- **Old code gates new code** — running behavior decides whether to accept proposed code
- **Quasiquote for captures** — behaviors that capture values from creation context use `` `(lambda ... ,captured ...) ``
- **Helper functions stay as regular Scheme** — note-derive-owner, bank-do-transfer etc. are resolved from the interaction environment at eval time

### Learnings
- **Avoid: raw paren counting in deeply nested CPS** — very easy to be off by one in the nested send/lambda chains. Use a paren-depth checker.
- **Prefer: quasiquote for splicing captured values** — `'(lambda ...)` for no captures, `` `(lambda ... ,var ...) `` for captures. Clean separation of template and data.
- **Insight: eval + interaction environment** — Chicken Scheme's `eval` resolves free variables from the interaction environment, so helper functions defined at top level are available to eval'd Code without explicit imports.

### Next
- Explore code-as-data for serialization / wire protocol
- Consider restricting eval to a sandbox environment
- Property-based testing for set-code interactions
