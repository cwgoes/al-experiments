;;; al.scm — "Everything is an Object" kernel
;;;
;;; Faithful implementation of SYSTEM.md: s-expressions as sole data type,
;;; five program operations, six built-in objects, kernel object, transactions.
;;;
;;; Chicken Scheme 5, no external dependencies.

;;; ============================================================
;;; Section 1: Constants
;;; ============================================================

;; Layer 1 — Identities (fixed)
(define KERNEL    0)   ; system identity — primordial persistent object
(define EXTERNAL  1)   ; external world — sentinel, not an object
;; Layer 2 — Program operations (fixed)
(define SEND      2)   ; * — program: send
(define RECALL    3)   ; ? — program: recall
(define FAIL      4)   ; program: abort
(define QUOTE     5)   ; ! — program: quote
;; Layer 3 — Dispatch tags (fixed)
(define PAIR_TAG  6)   ; pair closure tag
(define EXT_TAG   7)   ; external target tag
;; Layer 4 — Built-in objects (parameterizable)
(define HEAD      8)   ; built-in
(define TAIL      9)   ; built-in
(define PAIR      10)  ; built-in
(define EQUAL     11)  ; built-in
(define BRANCH    12)  ; built-in
(define INCREMENT 13)  ; built-in

;;; ============================================================
;;; Section 2: S-expression predicates & utilities
;;; ============================================================

;; In this system, atoms are exact non-negative integers.
(define (s-atom? x)
  (and (integer? x) (exact? x) (>= x 0)))

;; S-expression structural equality (recursive).
(define (s-equal? a b)
  (cond
    ((and (s-atom? a) (s-atom? b)) (eqv? a b))
    ((and (pair? a) (pair? b))
     (and (s-equal? (car a) (car b))
          (s-equal? (cdr a) (cdr b))))
    (else #f)))

;; Pair-chain utilities.
;; A pair-chain is terminated by 0 (NOT '()).
;; (cons e0 (cons e1 0)) is a 2-entry chain.

(define (pairchain-empty? chain) (eqv? chain 0))

(define (pairchain-length chain)
  (let loop ((c chain) (n 0))
    (if (eqv? c 0) n
        (loop (cdr c) (+ n 1)))))

(define (pairchain-ref chain i)
  ;; Returns element at position i, or #f if out of range.
  (let loop ((c chain) (j 0))
    (cond
      ((eqv? c 0) #f)
      ((= j i) (car c))
      (else (loop (cdr c) (+ j 1))))))

(define (pairchain-append chain entry)
  ;; Append entry at the end of a pair-chain. Returns new chain.
  (if (eqv? chain 0)
      (cons entry 0)
      (cons (car chain) (pairchain-append (cdr chain) entry))))

;; Alist helpers for pair-chains used as association lists.
;; Each entry is (cons key value). Chain terminated by 0.
(define (pairchain-assoc key chain)
  (let loop ((c chain))
    (cond
      ((eqv? c 0) #f)
      ((s-equal? (car (car c)) key) (car c))
      (else (loop (cdr c))))))

;;; ============================================================
;;; Section 3: Execution log (vector-based)
;;; ============================================================
;;; O(1) indexed access. Grows via vector-copy.

(define (elog-new . entries)
  ;; Create a new execution log from initial entries.
  (list->vector entries))

(define (elog-push log entry)
  ;; Append entry to log. Returns new vector.
  (let* ((len (vector-length log))
         (new (make-vector (+ len 1))))
    (let loop ((i 0))
      (when (< i len)
        (vector-set! new i (vector-ref log i))
        (loop (+ i 1))))
    (vector-set! new len entry)
    new))

(define (elog-length log) (vector-length log))

(define (elog-ref log i)
  ;; Returns element at position i, or #f if out of range.
  (if (and (>= i 0) (< i (vector-length log)))
      (vector-ref log i)
      #f))

(define (elog-top log)
  ;; log[-1]
  (let ((len (vector-length log)))
    (if (> len 0) (vector-ref log (- len 1)) #f)))

(define (elog-second log)
  ;; log[-2]
  (let ((len (vector-length log)))
    (if (> len 1) (vector-ref log (- len 2)) #f)))

;;; ============================================================
;;; Section 4: Built-in objects
;;; ============================================================

(define (builtin-dispatch target msg abort)
  ;; Dispatch to built-in object. Returns result or aborts.
  (cond
    ((eqv? target HEAD)
     (if (pair? msg) (car msg) (abort 'builtin-head-of-atom)))
    ((eqv? target TAIL)
     (if (pair? msg) (cdr msg) (abort 'builtin-tail-of-atom)))
    ((eqv? target PAIR)
     ;; Returns closure [PAIR_TAG, a]
     (cons PAIR_TAG msg))
    ((eqv? target EQUAL)
     (if (pair? msg)
         (if (s-equal? (car msg) (cdr msg)) 0 msg)
         (abort 'builtin-equal-of-atom)))
    ((eqv? target BRANCH)
     ;; Input: [test, [x, [y, _]]]
     (if (and (pair? msg)
              (pair? (cdr msg))
              (pair? (cdr (cdr msg))))
         (let ((test (car msg))
               (x    (car (cdr msg)))
               (y    (car (cdr (cdr msg)))))
           (if (s-atom? test) x y))
         (abort 'builtin-branch-malformed)))
    ((eqv? target INCREMENT)
     (if (s-atom? msg) (+ msg 1) (abort 'builtin-increment-of-pair)))
    (else (abort 'unknown-builtin))))

;;; ============================================================
;;; Section 5: Kernel state
;;; ============================================================
;;; Immutable state threaded through execution.
;;;
;;; The object registry is the kernel's persistent log. Each entry
;;; [creator, new_id] records one object creation. Identity N's program
;;; is in N's own log as the birth record (first entry). Identities start at 14.
;;;
;;; Persistent logs: pair-chain of (cons identity log-chain), terminated by 0.
;;; The kernel's log (identity 0) is stored here alongside user object logs.
;;; Pending: list of (list identity caller msg) — entries to commit.
;;; Pending externals: list of (list self target msg).

(define (make-kstate logs pending pending-ext dispatched-ext tx-log)
  (vector logs pending pending-ext dispatched-ext tx-log))

(define (kstate-logs s)           (vector-ref s 0))
(define (kstate-pending s)        (vector-ref s 1))
(define (kstate-pending-ext s)    (vector-ref s 2))
(define (kstate-dispatched-ext s) (vector-ref s 3))
(define (kstate-tx-log s)         (vector-ref s 4))

(define (kstate-initial)
  ;; Fresh kernel state. No logs, no pending.
  (make-kstate 0 '() '() '() '()))

;; The kernel's log (including pending entries) IS the object registry.
;; Identity N corresponds to entry N-14 in the kernel's log.

(define (kstate-kernel-log state)
  ;; Get the kernel's full log (committed + pending).
  (kstate-get-log KERNEL state))

(define (kstate-next-id state)
  ;; Next identity = 14 + number of entries in kernel's log (committed + pending).
  (+ 14 (pairchain-length (kstate-kernel-log state))))

(define (kstate-lookup-program id state)
  ;; Find program for persistent object id by reading the object's own log.
  ;; The first entry (birth record) is [creator, program]. Returns program or #f.
  (let ((log (kstate-get-log id state)))
    (let ((entry (pairchain-ref log 0)))
      (if entry
          (cdr entry)  ; entry is (cons creator program), program = cdr
          #f))))

(define (kstate-object-exists? id state)
  ;; Does persistent object with this id exist?
  ;; Checks the kernel's log for an entry at the right position.
  (and (s-atom? id)
       (>= id 14)
       (< (- id 14) (pairchain-length (kstate-kernel-log state)))))

(define (kstate-get-log id state)
  ;; Get persistent log for object id. Returns pair-chain (0 if empty).
  ;; Includes committed log PLUS pending entries for this object.
  (let ((committed
         (let loop ((logs (kstate-logs state)))
           (cond
             ((eqv? logs 0) 0)
             ((eqv? (car (car logs)) id) (cdr (car logs)))
             (else (loop (cdr logs)))))))
    ;; Append pending entries for this id (in emission order).
    (let loop ((pend (kstate-pending state)) (result committed))
      (if (null? pend)
          result
          (let ((entry (car pend)))
            (if (eqv? (car entry) id)
                ;; entry is (id caller msg) -> log entry is (cons caller msg)
                (loop (cdr pend)
                      (pairchain-append result (cons (cadr entry) (caddr entry))))
                (loop (cdr pend) result)))))))

(define (kstate-add-pending id caller msg state)
  ;; Add a pending log entry for object id.
  (make-kstate
    (kstate-logs state)
    (append (kstate-pending state) (list (list id caller msg)))
    (kstate-pending-ext state)
    (kstate-dispatched-ext state)
    (kstate-tx-log state)))

(define (kstate-add-pending-ext self target msg state)
  ;; Add a pending external send.
  (make-kstate
    (kstate-logs state)
    (kstate-pending state)
    (append (kstate-pending-ext state) (list (list self target msg)))
    (kstate-dispatched-ext state)
    (kstate-tx-log state)))

(define (kstate-commit state)
  ;; Commit all pending entries to persistent logs. Returns new state with empty pending.
  (let ((new-logs
         (let loop ((pend (kstate-pending state)) (logs (kstate-logs state)))
           (if (null? pend)
               logs
               (let* ((entry (car pend))
                      (id (car entry))
                      (caller (cadr entry))
                      (msg (caddr entry))
                      (log-entry (cons caller msg)))
                 (loop (cdr pend)
                       (kstate-update-log id log-entry logs)))))))
    (make-kstate
      new-logs
      '()
      '()
      (kstate-pending-ext state)
      (kstate-tx-log state))))

(define (kstate-update-log id entry logs)
  ;; Helper: append entry to the log for id within the logs pair-chain.
  (let loop ((l logs) (found #f))
    (cond
      ((and (eqv? l 0) (not found))
       ;; id not in logs yet — create new entry
       (cons (cons id (cons entry 0)) 0))
      ((eqv? l 0) 0)
      ((eqv? (car (car l)) id)
       (cons (cons id (pairchain-append (cdr (car l)) entry))
             (loop (cdr l) #t)))
      (else
       (cons (car l) (loop (cdr l) found))))))

;;; ============================================================
;;; Section 6: Interpreter
;;; ============================================================

(define (run log program state abort)
  ;; Core interpreter loop.
  ;; log: execution log (vector)
  ;; program: s-expression being interpreted
  ;; state: kernel state
  ;; abort: escape continuation
  ;; Returns: (cons result state')
  (cond
    ;; FAIL (bare atom 4) — abort
    ((and (s-atom? program) (eqv? program FAIL))
     (abort 'fail))

    ;; Any other atom — terminate, return log[-1]
    ((s-atom? program)
     (let ((top (elog-top log)))
       (if top
           (cons top state)
           (abort 'empty-log-at-termination))))

    ;; Must be a pair — check head
    ((pair? program)
     (let ((head (car program))
           (tail (cdr program)))
       (cond
         ;; [* k] — send: target=log[-1], msg=log[-2]
         ((and (s-atom? head) (eqv? head SEND))
          (let* ((target (elog-top log))
                 (msg    (elog-second log))
                 (self (elog-ref log 2))
                 (self-log (elog-ref log 3))
                 (caller (elog-ref log 4))
                 (k      tail))
            (if (or (eqv? target #f) (eqv? msg #f))
                (abort 'send-insufficient-log)
                (let ((send-result (al-send target msg self self-log caller state abort)))
                  (let ((result (car send-result))
                        (state* (cdr send-result)))
                    (run (elog-push log result) k state* abort))))))

         ;; [? i k] — recall: push log[i], continue k
         ((and (s-atom? head) (eqv? head RECALL))
          (if (not (pair? tail))
              (abort 'malformed-recall)
              (let ((i (car tail))
                    (k (cdr tail)))
                (if (not (s-atom? i))
                    (abort 'recall-non-atom-index)
                    (if (or (< i 0) (>= i (elog-length log)))
                        (abort 'recall-out-of-range)
                        (run (elog-push log (vector-ref log i)) k state abort))))))

         ;; [! d k] — quote: push d (d = head of tail, k = tail of tail)
         ((and (s-atom? head) (eqv? head QUOTE))
          (if (not (pair? tail))
              (abort 'malformed-quote)
              (let ((d (car tail))
                    (k (cdr tail)))
                (run (elog-push log d) k state abort))))

         ;; [d k] — push: push d, continue k
         (else
          (run (elog-push log head) tail state abort)))))))


;;; ============================================================
;;; Section 6b: Send dispatch
;;; ============================================================

(define (al-send target msg self self-log caller state abort)
  ;; Send dispatch. Returns (cons result state').
  ;; Cases checked in order per SYSTEM.md.
  (cond
    ;; Built-in (atoms 8-13)
    ((and (s-atom? target) (>= target 8) (< target 14))
     (cons (builtin-dispatch target msg abort) state))

    ;; Pair closure [PAIR_TAG, a] → [a, msg]
    ((and (pair? target) (eqv? (car target) PAIR_TAG))
     (cons (cons (cdr target) msg) state))

    ;; External target [EXT_TAG, x] → queue pending external, return 0
    ((and (pair? target) (eqv? (car target) EXT_TAG))
     (let ((x (cdr target)))
       (cons 0 (kstate-add-pending-ext self x msg state))))

    ;; Persistent object: kernel (0)
    ;; Two pending entries: [creator, new_id] on kernel's log (creation index),
    ;; [creator, program] on new object's log (birth record). Identity = 14 + position in kernel log.
    ((and (s-atom? target) (eqv? target KERNEL))
     (let* ((new-id (kstate-next-id state))
            (state*  (kstate-add-pending KERNEL self new-id state))
            (state** (kstate-add-pending new-id self msg state*)))
       (cons new-id state**)))

    ;; Persistent object: user-created
    ((and (s-atom? target) (kstate-object-exists? target state))
     (let* ((prog (kstate-lookup-program target state))
            (target-log (kstate-get-log target state))
            (elog (elog-new prog msg target target-log self))
            (result (run elog prog state abort))
            (val (car result))
            (state* (cdr result))
            ;; Add pending entry AFTER successful processing
            (state** (kstate-add-pending target self msg state*)))
       (cons val state**)))

    ;; Program send (any other pair) — ephemeral, inherits full context
    ((pair? target)
     (let* ((elog (elog-new target msg self self-log caller))
            (result (run elog target state abort)))
       result))

    ;; Anything else — abort
    (else (abort 'invalid-send-target))))

;;; ============================================================
;;; Section 7: Transaction (execute)
;;; ============================================================

(define (execute state program-input)
  ;; Entry point. program-input is (cons program input).
  ;; Returns (cons result state') on success, or (cons 'aborted state) on failure.
  ;; On abort, dispatched-ext is cleared (model returns ε for Ξ).
  ;; Each transaction is recorded in the tx-log as (list program-input result externals).
  (let* ((abort-tx-entry (list program-input 'aborted '()))
         (aborted-state (make-kstate (kstate-logs state) '() '() '()
                          (append (kstate-tx-log state) (list abort-tx-entry)))))
    (if (not (pair? program-input))
        (cons 'aborted aborted-state)
        (let ((program (car program-input))
              (input   (cdr program-input)))
          (call-with-current-continuation
            (lambda (abort)
              (let* ((elog (elog-new program input EXTERNAL 0 EXTERNAL))
                     (wrapped-abort (lambda (reason) (abort (cons 'aborted aborted-state))))
                     (result (run elog program state wrapped-abort))
                     (val (car result))
                     (state* (cdr result))
                     ;; Commit
                     (state** (kstate-commit state*))
                     ;; Record success in tx-log
                     (success-entry (list program-input val (kstate-dispatched-ext state**)))
                     (state*** (make-kstate
                                 (kstate-logs state**)
                                 (kstate-pending state**)
                                 (kstate-pending-ext state**)
                                 (kstate-dispatched-ext state**)
                                 (append (kstate-tx-log state**) (list success-entry)))))
                (cons val state***))))))))

;;; ============================================================
;;; Section 8: Test harness
;;; ============================================================

(define test-count 0)
(define pass-count 0)

(define (run-test name thunk)
  (set! test-count (+ test-count 1))
  (let ((result (thunk)))
    (if result
        (begin
          (set! pass-count (+ pass-count 1))
          (display (string-append "  PASS: " name "\n")))
        (display (string-append "  FAIL: " name "\n")))))

(define (test-summary)
  (display (string-append "\n"
                          (number->string pass-count) "/"
                          (number->string test-count) " tests passed\n")))

;;; ============================================================
;;; Section 9: Program constructors
;;; ============================================================
;;; Convenience functions for building programs.

(define (prog-end)    0)           ; terminate (any non-FAIL atom)
(define (prog-fail)   FAIL)        ; bare FAIL atom = abort
(define (prog-send k) (cons SEND k))        ; [* k]
(define (prog-recall i k) (cons RECALL (cons i k)))  ; [? i k]
(define (prog-quote d k) (cons QUOTE (cons d k)))    ; [! d k]
(define (prog-push d k) (cons d k))                  ; [d k]

;;; ============================================================
;;; Section 10: Tests
;;; ============================================================

(display "Running tests...\n\n")

;; ---- Category 1: Basic operations ----

(display "--- Basic operations ---\n")

(run-test "echo: push input, terminate"
  ;; Program: [? 1 0] — recall position 1 (input), terminate
  ;; Input: 42
  ;; Expected: 42
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-recall 1 (prog-end)))
           (result (execute state (cons prog 42))))
      (eqv? (car result) 42))))

(run-test "push literal value"
  ;; Program: [! 99 0] — quote 99, terminate → returns 99
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-quote 99 (prog-end)))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 99))))

(run-test "quote prevents interpretation"
  ;; Program: [! [* 0] 0] — quote the pair (cons SEND 0), terminate
  ;; Should push the pair as data, not interpret * as send
  (lambda ()
    (let* ((state (kstate-initial))
           (send-pair (cons SEND (prog-end)))
           (prog (prog-quote send-pair (prog-end)))
           (result (execute state (cons prog 0))))
      (and (pair? (car result))
           (eqv? (car (car result)) SEND)))))

(run-test "fail aborts transaction"
  ;; Program: FAIL (bare atom 4)
  (lambda ()
    (let* ((state (kstate-initial))
           (result (execute state (cons (prog-fail) 0))))
      (eqv? (car result) 'aborted))))

(run-test "recall position 0 returns program"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-recall 0 (prog-end)))
           (result (execute state (cons prog 0))))
      ;; Position 0 = the program itself
      (s-equal? (car result) prog))))

(run-test "recall position 1 returns input"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-recall 1 (prog-end)))
           (result (execute state (cons prog 77))))
      (eqv? (car result) 77))))

(run-test "recall position 2 returns self (1 at top level)"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-recall 2 (prog-end)))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 1))))

(run-test "recall position 3 returns persistent log (0 at top level)"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-recall 3 (prog-end)))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 0))))

(run-test "recall position 4 returns caller identity (1 at top level)"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-recall 4 (prog-end)))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 1))))

;; ---- Category 2: Built-in objects ----

(display "\n--- Built-in objects ---\n")

(run-test "HEAD of pair"
  ;; Push (cons 10 20), push HEAD, send → head = 10
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-quote (cons 10 20)
                   (prog-quote HEAD
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 10))))

(run-test "HEAD of atom aborts"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-quote 42
                   (prog-quote HEAD
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 'aborted))))

(run-test "TAIL of pair"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-quote (cons 10 20)
                   (prog-quote TAIL
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 20))))

(run-test "TAIL of atom aborts"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-quote 42
                   (prog-quote TAIL
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 'aborted))))

(run-test "PAIR creates closure"
  ;; Push 10, push PAIR, send → [PAIR_TAG, 10]
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-quote 10
                   (prog-quote PAIR
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (and (pair? (car result))
           (eqv? (car (car result)) PAIR_TAG)
           (eqv? (cdr (car result)) 10)))))

(run-test "PAIR closure completes pair via send"
  ;; Build closure, then send 20 to it
  (lambda ()
    (let* ((state (kstate-initial))
           ;; Step 1: push 10, push PAIR, send → closure at log[7]
           ;; Step 2: push 20 (msg), recall 7 (target=closure), send
           (prog (prog-quote 10
                   (prog-quote PAIR
                     (prog-send
                       (prog-quote 20
                         (prog-recall 7
                           (prog-send (prog-end))))))))
           (result (execute state (cons prog 0))))
      ;; Result should be [10, 20]
      (and (pair? (car result))
           (eqv? (car (car result)) 10)
           (eqv? (cdr (car result)) 20)))))

(run-test "EQUAL: equal atoms"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-quote (cons 42 42)
                   (prog-quote EQUAL
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 0))))

(run-test "EQUAL: unequal atoms"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-quote (cons 42 43)
                   (prog-quote EQUAL
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (and (pair? (car result))
           (eqv? (car (car result)) 42)
           (eqv? (cdr (car result)) 43)))))

(run-test "EQUAL: equal pairs"
  (lambda ()
    (let* ((state (kstate-initial))
           (a (cons 1 (cons 2 3)))
           (b (cons 1 (cons 2 3)))
           (prog (prog-quote (cons a b)
                   (prog-quote EQUAL
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 0))))

(run-test "BRANCH: atom test selects x"
  ;; [test, [x, [y, _]]] where test=0 (atom) → x
  (lambda ()
    (let* ((state (kstate-initial))
           (input (cons 0 (cons 100 (cons 200 0))))
           (prog (prog-quote input
                   (prog-quote BRANCH
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 100))))

(run-test "BRANCH: pair test selects y"
  (lambda ()
    (let* ((state (kstate-initial))
           (input (cons (cons 1 2) (cons 100 (cons 200 0))))
           (prog (prog-quote input
                   (prog-quote BRANCH
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 200))))

(run-test "INCREMENT"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-quote 41
                   (prog-quote INCREMENT
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 42))))

;; ---- Category 3: Object creation and messaging ----

(display "\n--- Objects ---\n")

(run-test "create object via kernel send"
  ;; Push echo-program, push KERNEL, send → returns new identity
  (lambda ()
    (let* ((state (kstate-initial))
           ;; echo program: [? 1 0] (recall input, terminate)
           (echo-prog (prog-recall 1 (prog-end)))
           (prog (prog-quote echo-prog
                   (prog-quote KERNEL
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      ;; Should return identity ≥ 14
      (and (s-atom? (car result))
           (>= (car result) 14)))))

(run-test "send message to persistent object"
  ;; Create echo object, then send it a message
  (lambda ()
    (let* ((state (kstate-initial))
           (echo-prog (prog-recall 1 (prog-end)))
           ;; Create object: push echo-prog, push KERNEL, send → id at log[7]
           ;; Send msg: push 42 (msg), recall 7 (target=id), send
           (prog (prog-quote echo-prog
                   (prog-quote KERNEL
                     (prog-send
                       (prog-quote 42
                         (prog-recall 7
                           (prog-send (prog-end))))))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 42))))

(run-test "object identity is stable"
  ;; Create two objects in separate txs, their IDs should be different
  (lambda ()
    (let* ((state0 (kstate-initial))
           (echo-prog (prog-recall 1 (prog-end)))
           (prog1 (prog-quote echo-prog
                    (prog-quote KERNEL
                      (prog-send (prog-end)))))
           (r1 (execute state0 (cons prog1 0)))
           (id1 (car r1))
           (state1 (cdr r1))
           (r2 (execute state1 (cons prog1 0)))
           (id2 (car r2)))
      (and (s-atom? id1) (s-atom? id2) (not (eqv? id1 id2))))))

(run-test "object sees its own identity"
  ;; Create object whose program recalls position 2 (its identity)
  (lambda ()
    (let* ((state (kstate-initial))
           ;; Program: [? 2 0] — recall own identity, terminate
           (self-prog (prog-recall 2 (prog-end)))
           ;; Create: push prog, push KERNEL, send → id at log[7]
           ;; Send: push 0 (msg), recall 7 (target), send
           (prog (prog-quote self-prog
                   (prog-quote KERNEL
                     (prog-send
                       (prog-quote 0
                         (prog-recall 7
                           (prog-send (prog-end))))))))
           (result (execute state (cons prog 0))))
      ;; The object should return its own identity (14, first allocated)
      (eqv? (car result) 14))))

(run-test "object accesses persistent log"
  ;; Create echo object, send it a message across txs, verify echo works
  (lambda ()
    (let* ((state0 (kstate-initial))
           (echo-prog (prog-recall 1 (prog-end)))
           ;; TX1: Create object
           (prog1 (prog-quote echo-prog
                    (prog-quote KERNEL
                      (prog-send (prog-end)))))
           (r1 (execute state0 (cons prog1 0)))
           (obj-id (car r1))
           (state1 (cdr r1))
           ;; TX2: Send message 100
           (prog2 (prog-quote 100
                    (prog-push obj-id
                      (prog-send (prog-end)))))
           (r2 (execute state1 (cons prog2 0))))
      (eqv? (car r2) 100))))

(run-test "multi-object interaction"
  ;; Create two echo objects in one tx, send to each, verify last result
  (lambda ()
    (let* ((state (kstate-initial))
           (echo-prog (prog-recall 1 (prog-end)))
           ;; Create A (id at log[7]), create B (id at log[10])
           ;; Send 42 to A, send 99 to B
           (prog (prog-quote echo-prog
                   (prog-quote KERNEL
                     (prog-send
                       (prog-quote echo-prog
                         (prog-quote KERNEL
                           (prog-send
                             (prog-quote 42
                               (prog-recall 7
                                 (prog-send
                                   (prog-quote 99
                                     (prog-recall 10
                                       (prog-send (prog-end))))))))))))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 99))))

(run-test "persistent object sees caller identity at position 4"
  ;; Create B (returns position 4 = caller), create A (sends to B),
  ;; top-level sends to A → A sends to B → B returns A's identity
  (lambda ()
    (let* ((state (kstate-initial))
           ;; B's program: recall position 4 (caller identity), terminate
           (b-prog (prog-recall 4 (prog-end)))
           ;; A's program: push 42 (msg for B), push 14 (B's known id), send, terminate
           (a-prog (prog-quote 42
                     (prog-quote 14
                       (prog-send (prog-end)))))
           ;; Top-level: create B (id=14), create A (id=15), send 0 to A
           (prog (prog-quote b-prog
                   (prog-quote KERNEL
                     (prog-send
                       (prog-quote a-prog
                         (prog-quote KERNEL
                           (prog-send
                             ;; B-id at log[7], A-id at log[10]
                             (prog-quote 0
                               (prog-recall 10
                                 (prog-send (prog-end)))))))))))
           (result (execute state (cons prog 0))))
      ;; B was called by A (id=15), so B returns 15
      (eqv? (car result) 15))))

(run-test "ephemeral program inherits caller at position 4"
  ;; Create object B (returns position 4), send to B via an ephemeral function
  ;; from top level. B should see caller=1 (external identity, inherited through ephemeral)
  (lambda ()
    (let* ((state0 (kstate-initial))
           ;; B's program: recall position 4 (caller), terminate
           (b-prog (prog-recall 4 (prog-end)))
           ;; TX1: Create B
           (prog1 (prog-quote b-prog
                    (prog-quote KERNEL
                      (prog-send (prog-end)))))
           (r1 (execute state0 (cons prog1 0)))
           (obj-id (car r1))
           (state1 (cdr r1))
           ;; TX2: Call B through an ephemeral function
           ;; The ephemeral function sends 42 to B
           (func-prog (prog-quote 42
                        (prog-push obj-id
                          (prog-send (prog-end)))))
           (prog2 (prog-quote 0
                    (prog-quote func-prog
                      (prog-send (prog-end)))))
           (r2 (execute state1 (cons prog2 0))))
      ;; B's caller (position 4) should be 1 — the external identity
      ;; inherited through the ephemeral function
      (eqv? (car r2) 1))))

(run-test "object reads position 3 (persistent log with birth record)"
  ;; Create object that returns its persistent log, verify it sees birth record
  (lambda ()
    (let* ((state0 (kstate-initial))
           ;; Object program: recall position 3, terminate → returns persistent log
           (log-prog (prog-recall 3 (prog-end)))
           ;; TX1: Create object
           (prog1 (prog-quote log-prog
                    (prog-quote KERNEL
                      (prog-send (prog-end)))))
           (r1 (execute state0 (cons prog1 0)))
           (obj-id (car r1))
           (state1 (cdr r1))
           ;; TX2: Send message to object (it returns its log)
           (prog2 (prog-quote 100
                    (prog-push obj-id
                      (prog-send (prog-end)))))
           (r2 (execute state1 (cons prog2 0)))
           (state2 (cdr r2)))
      ;; In TX2, the object's persistent log contains the birth record:
      ;; [creator=1 (EXTERNAL), program=log-prog]
      ;; The pending entry [caller=1, msg=100] is emitted AFTER this execution.
      (and (pair? (car r2))
           (pair? (car (car r2)))
           (eqv? (car (car (car r2))) 1)              ; creator = EXTERNAL
           (s-equal? (cdr (car (car r2))) log-prog)   ; program = log-prog
           (eqv? (cdr (car r2)) 0)))))

;; ---- Category 4: Transactions ----

(display "\n--- Transactions ---\n")

(run-test "commit persists across transactions"
  (lambda ()
    (let* ((state0 (kstate-initial))
           (echo-prog (prog-recall 1 (prog-end)))
           ;; TX1: Create object
           (prog1 (prog-quote echo-prog
                    (prog-quote KERNEL
                      (prog-send (prog-end)))))
           (r1 (execute state0 (cons prog1 0)))
           (state1 (cdr r1))
           (obj-id (car r1))
           ;; TX2: Send to that object — should still exist
           (prog2 (prog-quote 42
                    (prog-push obj-id
                      (prog-send (prog-end)))))
           (r2 (execute state1 (cons prog2 0))))
      (eqv? (car r2) 42))))

(run-test "rollback discards pending"
  ;; Create object, then fail — object should not exist in next tx
  (lambda ()
    (let* ((state0 (kstate-initial))
           (echo-prog (prog-recall 1 (prog-end)))
           ;; TX1: Create object then fail
           (prog1 (prog-quote echo-prog
                    (prog-quote KERNEL
                      (prog-send
                        (prog-fail)))))
           (r1 (execute state0 (cons prog1 0)))
           (state1 (cdr r1)))
      ;; State should be unchanged (original state0)
      ;; The abort returns (cons 'aborted state0)
      (eqv? (kstate-next-id state1) 14))))

(run-test "multi-tx persistence: log grows"
  ;; Create object that returns persistent log, send multiple messages across txs
  (lambda ()
    (let* ((state0 (kstate-initial))
           (log-prog (prog-recall 3 (prog-end)))
           ;; TX1: Create
           (prog1 (prog-quote log-prog
                    (prog-quote KERNEL
                      (prog-send (prog-end)))))
           (r1 (execute state0 (cons prog1 0)))
           (obj-id (car r1))
           (state1 (cdr r1))
           ;; TX2: Send msg 100
           (prog2 (prog-quote 100
                    (prog-push obj-id
                      (prog-send (prog-end)))))
           (r2 (execute state1 (cons prog2 0)))
           (state2 (cdr r2))
           ;; TX3: Send msg 200, object returns its log
           (prog3 (prog-quote 200
                    (prog-push obj-id
                      (prog-send (prog-end)))))
           (r3 (execute state2 (cons prog3 0))))
      ;; Object in TX3 should see log with 2 entries:
      ;; Entry 0: birth record [creator=1, program=log-prog]
      ;; Entry 1: [caller=1, msg=100] from TX2
      ;; (entry from TX3 is pending, emitted AFTER)
      (let ((log-val (car r3)))
        (and (pair? log-val)
             ;; First entry: birth record
             (eqv? (car (car log-val)) 1)                ; creator = EXTERNAL
             (s-equal? (cdr (car log-val)) log-prog)     ; program
             ;; Second entry: TX2 message
             (pair? (cdr log-val))
             (eqv? (car (car (cdr log-val))) 1)          ; caller = EXTERNAL
             (eqv? (cdr (car (cdr log-val))) 100)        ; msg = 100
             ;; No more entries
             (eqv? (cdr (cdr log-val)) 0))))))

(run-test "read-your-writes within transaction"
  ;; Create object, send two messages in same tx — second should see first in log
  (lambda ()
    (let* ((state0 (kstate-initial))
           ;; Object program: recall position 3 (persistent log), terminate
           (log-prog (prog-recall 3 (prog-end)))
           ;; TX1: Create object, send msg1, send msg2
           (prog1 (prog-quote log-prog
                    (prog-quote KERNEL
                      (prog-send
                        ;; obj-id at log[7]
                        ;; Send msg 100: push 100, recall 7, send
                        (prog-quote 100
                          (prog-recall 7
                            (prog-send
                              ;; First send returns birth record log - at log[10]
                              ;; Send msg 200: push 200, recall 7, send
                              (prog-quote 200
                                (prog-recall 7
                                  (prog-send (prog-end)))))))))))
           (r1 (execute state0 (cons prog1 0))))
      ;; Second invocation should see birth record + pending entry from first invocation
      ;; log = [birth_record, [1, 100], 0]
      ;; birth_record = [1, log-prog]
      (let ((log-val (car r1)))
        (and (pair? log-val)
             ;; First entry: birth record [creator=1, program=log-prog]
             (eqv? (car (car log-val)) 1)
             (s-equal? (cdr (car log-val)) log-prog)
             ;; Second entry: [caller=1, msg=100]
             (pair? (cdr log-val))
             (eqv? (car (car (cdr log-val))) 1)    ; caller = EXTERNAL
             (eqv? (cdr (car (cdr log-val))) 100)  ; msg = 100
             )))))

(run-test "self-send via kernel creates new object"
  (lambda ()
    (let* ((state0 (kstate-initial))
           (echo-prog (prog-recall 1 (prog-end)))
           ;; Create two objects in one tx
           (prog1 (prog-quote echo-prog
                    (prog-quote KERNEL
                      (prog-send
                        (prog-quote echo-prog
                          (prog-quote KERNEL
                            (prog-send (prog-end))))))))
           (r1 (execute state0 (cons prog1 0))))
      ;; First object gets id 14, second gets 15
      (eqv? (car r1) 15))))

(run-test "failed tx preserves original state"
  (lambda ()
    (let* ((state0 (kstate-initial))
           (echo-prog (prog-recall 1 (prog-end)))
           ;; TX1: Create object successfully
           (prog1 (prog-quote echo-prog
                    (prog-quote KERNEL
                      (prog-send (prog-end)))))
           (r1 (execute state0 (cons prog1 0)))
           (state1 (cdr r1))
           ;; TX2: Try to create another object but fail
           (prog2 (prog-quote echo-prog
                    (prog-quote KERNEL
                      (prog-send
                        (prog-fail)))))
           (r2 (execute state1 (cons prog2 0)))
           (state2 (cdr r2)))
      ;; state2 should equal state1 — failed tx doesn't modify state
      (eqv? (kstate-next-id state2) (kstate-next-id state1)))))

;; ---- Category 5: Ephemeral objects (pair-as-function) ----

(display "\n--- Ephemeral objects ---\n")

(run-test "pair-as-function: program send"
  ;; Send to a program (pair) — runs it as ephemeral function
  ;; The target program is [? 1 0] (echo — recall input, terminate)
  ;; Input to the function is the msg
  (lambda ()
    (let* ((state (kstate-initial))
           (func-prog (prog-recall 1 (prog-end)))  ; echo function
           ;; Push 42 (msg), push func-prog (target), send
           (prog (prog-quote 42
                   (prog-quote func-prog
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 42))))

(run-test "ephemeral inherits context"
  ;; Ephemeral function at top level: position 2 should be 1 (EXTERNAL identity)
  (lambda ()
    (let* ((state (kstate-initial))
           (func-prog (prog-recall 2 (prog-end)))  ; returns position 2
           (prog (prog-quote 0
                   (prog-quote func-prog
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      ;; At top level, self = 1 (EXTERNAL)
      (eqv? (car result) 1))))

(run-test "ephemeral has no persistent effects"
  ;; Send to ephemeral function, verify no pending entries created
  (lambda ()
    (let* ((state0 (kstate-initial))
           (func-prog (prog-recall 1 (prog-end)))
           (prog (prog-quote 42
                   (prog-quote func-prog
                     (prog-send (prog-end)))))
           (r1 (execute state0 (cons prog 0)))
           (state1 (cdr r1)))
      ;; No objects should have been created
      (eqv? (kstate-next-id state1) 14))))

;; ---- Category 6: Closures and externals ----

(display "\n--- Closures and externals ---\n")

(run-test "pair closure dispatch"
  ;; Manually construct a pair closure and send to it
  (lambda ()
    (let* ((state (kstate-initial))
           (closure (cons PAIR_TAG 10))  ; [PAIR_TAG, 10]
           ;; Push 20 (msg), push closure (target), send → [10, 20]
           (prog (prog-quote 20
                   (prog-quote closure
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (and (pair? (car result))
           (eqv? (car (car result)) 10)
           (eqv? (cdr (car result)) 20)))))

(run-test "external send queues and returns 0"
  (lambda ()
    (let* ((state (kstate-initial))
           (ext-target (cons EXT_TAG 99))  ; [EXT_TAG, 99]
           ;; Push 42 (msg), push ext-target (target), send → 0
           (prog (prog-quote 42
                   (prog-quote ext-target
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 0))))

(run-test "committed external sends available after commit"
  (lambda ()
    (let* ((state0 (kstate-initial))
           (ext-target (cons EXT_TAG 99))
           (prog (prog-quote 42
                   (prog-quote ext-target
                     (prog-send (prog-end)))))
           (result (execute state0 (cons prog 0)))
           (state1 (cdr result)))
      ;; Transaction succeeded; dispatched-ext should have the external send
      (and (eqv? (car result) 0)
           (not (null? (kstate-dispatched-ext state1)))
           (let ((ext (car (kstate-dispatched-ext state1))))
             ;; ext is (list self target msg) = (1 99 42)
             (and (eqv? (car ext) 1)
                  (eqv? (cadr ext) 99)
                  (eqv? (caddr ext) 42)))))))

(run-test "external sends discarded on abort"
  (lambda ()
    (let* ((state0 (kstate-initial))
           (ext-target (cons EXT_TAG 99))
           ;; Send to external, then fail
           (prog (prog-quote 42
                   (prog-quote ext-target
                     (prog-send
                       (prog-fail)))))
           (r1 (execute state0 (cons prog 0)))
           (state1 (cdr r1)))
      ;; State should be unchanged
      (and (eqv? (car r1) 'aborted)
           (null? (kstate-pending-ext state1))))))

;; ---- Category 7: Error cases ----

(display "\n--- Error cases ---\n")

(run-test "send to unallocated atom aborts"
  (lambda ()
    (let* ((state (kstate-initial))
           ;; Send to atom 50 — not a builtin, not persistent → abort
           (prog (prog-quote 42
                   (prog-quote 50
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 'aborted))))

(run-test "send to program op atom aborts"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-quote 42
                   (prog-quote SEND   ; atom 2 — program op, not a valid target
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 'aborted))))

(run-test "recall out of range aborts"
  (lambda ()
    (let* ((state (kstate-initial))
           ;; Log has 5 entries (prog, input, ctx, plog, caller)
           ;; Recalling position 99 should abort
           (prog (prog-recall 109 (prog-end)))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 'aborted))))

(run-test "INCREMENT of pair aborts"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-quote (cons 1 2)
                   (prog-quote INCREMENT
                     (prog-send (prog-end)))))
           (result (execute state (cons prog 0))))
      (eqv? (car result) 'aborted))))

;; ---- Category 8: Delegation patterns ----

(display "\n--- Delegation ---\n")

(run-test "self-recursion: recall position 0"
  ;; Program recalls its own code (position 0) — foundation for self-recursion
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-recall 0 (prog-end)))
           (result (execute state (cons prog 0))))
      (s-equal? (car result) prog))))

(run-test "clone via kernel send"
  ;; Create object A, then create object B with same program
  (lambda ()
    (let* ((state0 (kstate-initial))
           (echo-prog (prog-recall 1 (prog-end)))
           ;; TX1: Create A
           (prog1 (prog-quote echo-prog
                    (prog-quote KERNEL
                      (prog-send (prog-end)))))
           (r1 (execute state0 (cons prog1 0)))
           (id-a (car r1))
           (state1 (cdr r1))
           ;; TX2: Create B with same program (clone)
           (prog2 (prog-quote echo-prog
                    (prog-quote KERNEL
                      (prog-send (prog-end)))))
           (r2 (execute state1 (cons prog2 0)))
           (id-b (car r2))
           (state2 (cdr r2)))
      ;; A and B should have different identities
      (and (not (eqv? id-a id-b))
           (eqv? id-a 14)
           (eqv? id-b 15)))))

(run-test "counter via log traversal"
  ;; Verify object sees its persistent log grow across transactions
  (lambda ()
    (let* ((state0 (kstate-initial))
           ;; Object that returns its persistent log
           (log-prog (prog-recall 3 (prog-end)))
           ;; TX1: Create
           (prog1 (prog-quote log-prog
                    (prog-quote KERNEL
                      (prog-send (prog-end)))))
           (r1 (execute state0 (cons prog1 0)))
           (obj-id (car r1))
           (state1 (cdr r1))
           ;; TX2: Send first message
           (prog2 (prog-quote 100
                    (prog-push obj-id
                      (prog-send (prog-end)))))
           (r2 (execute state1 (cons prog2 0)))
           (state2 (cdr r2))
           ;; TX3: Send second message — should see first in log
           (prog3 (prog-quote 200
                    (prog-push obj-id
                      (prog-send (prog-end)))))
           (r3 (execute state2 (cons prog3 0)))
           (log-val (car r3)))
      ;; log-val should be pair-chain with 2 entries:
      ;; Entry 0: birth record [creator=1, program=log-prog]
      ;; Entry 1: [caller=1, msg=100]
      ;; (the current message 200 is pending, not yet visible)
      (and (pair? log-val)
           ;; Birth record
           (eqv? (car (car log-val)) 1)
           (s-equal? (cdr (car log-val)) log-prog)
           ;; TX2 message
           (pair? (cdr log-val))
           (eqv? (car (car (cdr log-val))) 1)
           (eqv? (cdr (car (cdr log-val))) 100)
           (eqv? (cdr (cdr log-val)) 0)))))  ; exactly 2 entries

(run-test "transaction log records successful transaction"
  (lambda ()
    (let* ((state (kstate-initial))
           (prog (prog-recall 1 (prog-end)))
           (result (execute state (cons prog 42)))
           (val (car result))
           (state* (cdr result))
           (tx-log (kstate-tx-log state*)))
      (and (= (length tx-log) 1)
           (eqv? (cadr (car tx-log)) val)))))

(run-test "transaction log records failed transaction"
  (lambda ()
    (let* ((state (kstate-initial))
           (result (execute state (cons (prog-fail) 0)))
           (state* (cdr result))
           (tx-log (kstate-tx-log state*)))
      (and (= (length tx-log) 1)
           (eqv? (cadr (car tx-log)) 'aborted)))))

(test-summary)
