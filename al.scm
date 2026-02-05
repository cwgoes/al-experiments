;;; al.scm — AL event-sourcing kernel and object system prototype
;;;
;;; See README.md for the formal model this implements.

(import (srfi 1))  ; list library: filter, append-map, etc.

;;; ============================================================
;;; EventLog
;;; ============================================================
;;; A finite sequence of events. Event IDs are 0-based indices.
;;; Three primitive operations: append, scan, get.

(define empty-log '())

(define (event-log-append event log)
  ;; Returns (event-id . new-log)
  (cons (length log) (append log (list event))))

(define (event-log-scan pred log)
  ;; Returns list of event-ids where (pred event) holds
  (let loop ((i 0) (events log) (acc '()))
    (if (null? events)
        (reverse acc)
        (loop (+ i 1)
              (cdr events)
              (if (pred (car events))
                  (cons i acc)
                  acc)))))

(define (event-log-get id log)
  ;; Returns event at index, or #f
  (if (and (integer? id) (>= id 0) (< id (length log)))
      (list-ref log id)
      #f))

;;; ============================================================
;;; Event
;;; ============================================================
;;; A committed transaction record.

(define-record-type event
  (make-event created delivered)
  event?
  (created   event-created)    ; alist: ((oid . behavior) ...)
  (delivered event-delivered))  ; alist: ((oid msg1 msg2 ...) ...)

;;; ============================================================
;;; Program (free monad)
;;; ============================================================

(define (al-return value)       (list 'return value))
(define (al-send oid msg k)     (list 'send oid msg k))
(define (al-read-history k)     (list 'read-history k))
(define (al-read-self k)        (list 'read-self k))
(define (al-read-caller k)      (list 'read-caller k))
(define (al-create behavior k)  (list 'create behavior k))
(define (al-fail err)           (list 'fail err))

(define program-tag car)

;; Monadic bind: compose program p with continuation f
(define (al-bind p f)
  (case (program-tag p)
    ((return)       (f (cadr p)))
    ((fail)         p)
    ((send)         (al-send (cadr p) (caddr p)
                             (lambda (v) (al-bind ((cadddr p) v) f))))
    ((read-history) (al-read-history
                     (lambda (h) (al-bind ((cadr p) h) f))))
    ((read-self)    (al-read-self
                     (lambda (id) (al-bind ((cadr p) id) f))))
    ((read-caller)  (al-read-caller
                     (lambda (id) (al-bind ((cadr p) id) f))))
    ((create)       (al-create (cadr p)
                               (lambda (oid) (al-bind ((caddr p) oid) f))))))

;;; ============================================================
;;; Transaction State
;;; ============================================================

(define-record-type tx-state
  (make-tx-state log created delivered next-id)
  tx-state?
  (log       tx-log)        ; committed EventLog (read-only during tx)
  (created   tx-created)    ; alist: ((oid . behavior) ...)
  (delivered tx-delivered)   ; alist: ((oid msg1 msg2 ...) ...)
  (next-id   tx-next-id))   ; counter for fresh object IDs

(define (tx-add-created s oid behavior)
  (make-tx-state (tx-log s)
                 (cons (cons oid behavior) (tx-created s))
                 (tx-delivered s)
                 (+ (tx-next-id s) 1)))

(define (tx-add-delivered s oid msg)
  (let ((current (assv oid (tx-delivered s))))
    (make-tx-state
     (tx-log s)
     (tx-created s)
     (if current
         (map (lambda (entry)
                (if (eqv? (car entry) oid)
                    (append entry (list msg))
                    entry))
              (tx-delivered s))
         (cons (list oid msg) (tx-delivered s)))
     (tx-next-id s))))

;;; ============================================================
;;; Sentinel (top-level identity)
;;; ============================================================

(define sentinel-id 'sentinel)

;;; ============================================================
;;; Derived Operations
;;; ============================================================
;;; Built on scan/get. Used by executor, not exposed to programs.

(define (objects-in-log log)
  (append-map (lambda (ev) (map car (event-created ev))) log))

(define (object-exists? oid state)
  (or (assv oid (tx-created state))
      (memv oid (objects-in-log (tx-log state)))))

(define (get-behavior oid state)
  (let ((in-tx (assv oid (tx-created state))))
    (if in-tx
        (cdr in-tx)
        (let loop ((events (tx-log state)))
          (if (null? events)
              #f
              (let ((found (assv oid (event-created (car events)))))
                (if found
                    (cdr found)
                    (loop (cdr events)))))))))

(define (get-history oid state)
  (let ((committed
         (append-map (lambda (ev)
                       (let ((entry (assv oid (event-delivered ev))))
                         (if entry (cdr entry) '())))
                     (tx-log state)))
        (in-tx
         (let ((entry (assv oid (tx-delivered state))))
           (if entry (cdr entry) '()))))
    (append committed in-tx)))

(define (current-code oid state)
  (let ((creation-code (get-behavior oid state))
        (history (get-history oid state)))
    (fold (lambda (msg code)
            (if (and (pair? msg) (eq? (car msg) 'set-code))
                (cadr msg)
                code))
          creation-code
          history)))

;;; ============================================================
;;; Executor
;;; ============================================================
;;; exec : Program(A) x ObjID x ObjID x TxState x (Err -> ⊥) -> (A . TxState)
;;; The second ObjID is the caller (who sent the message that triggered this).

(define (exec program ctx caller state abort)
  (case (program-tag program)
    ((return)
     (cons (cadr program) state))

    ((fail)
     (abort (list 'fail (cadr program))))

    ((read-self)
     (let ((k (cadr program)))
       (exec (k ctx) ctx caller state abort)))

    ((read-caller)
     (let ((k (cadr program)))
       (exec (k caller) ctx caller state abort)))

    ((read-history)
     (let ((k (cadr program)))
       (exec (k (get-history ctx state)) ctx caller state abort)))

    ((create)
     (let ((b (cadr program))
           (k (caddr program)))
       (let* ((oid (tx-next-id state))
              (state* (tx-add-created state oid b)))
         (exec (k oid) ctx caller state* abort))))

    ((send)
     (let ((oid (cadr program))
           (msg (caddr program))
           (k (cadddr program)))
       (if (not (object-exists? oid state))
           (abort (list 'fail (list 'nonexistent-object oid)))
           (let* ((code (current-code oid state))
                  (b (eval code))
                  ;; behavior runs WITHOUT current message in history
                  (result (exec (b msg) oid ctx state abort))
                  (v (car result))
                  (state* (cdr result))
                  ;; message appended AFTER behavior returns successfully
                  (state** (tx-add-delivered state* oid msg)))
             ;; continue with original caller
             (exec (k v) ctx caller state** abort)))))

    (else
     (abort (list 'fail (list 'unknown-program-tag (program-tag program)))))))

;;; ============================================================
;;; Transaction Execution
;;; ============================================================
;;; run : Program(A) x EventLog -> (ok A EventLog) | (fail Err)

(define (fresh-id log)
  (length (objects-in-log log)))

(define (run program log)
  (call-with-current-continuation
   (lambda (abort)
     (let* ((s0 (make-tx-state log '() '() (fresh-id log)))
            (result (exec program sentinel-id #f s0 abort))
            (value (car result))
            (final (cdr result))
            (ev (make-event (tx-created final) (tx-delivered final)))
            (new-log (cdr (event-log-append ev log))))
       (list 'ok value new-log)))))

;;; ============================================================
;;; Tests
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

(display "Running tests...\n\n")

;; --- Echo object: returns whatever message it receives ---

(define echo-behavior
  '(lambda (msg) (al-return msg)))

(run-test "echo object"
  (lambda ()
    (let ((result (run (al-create echo-behavior (lambda (oid)
                         (al-send oid 'hello (lambda (response)
                           (al-return response)))))
                       empty-log)))
      (and (eq? (car result) 'ok)
           (eq? (cadr result) 'hello)))))

;; --- read-self returns object identity ---

(define self-aware-behavior
  '(lambda (msg)
    (al-read-self (lambda (my-id)
      (al-return (list 'i-am my-id))))))

(run-test "read-self"
  (lambda ()
    (let ((result (run (al-create self-aware-behavior (lambda (oid)
                         (al-send oid 'who (lambda (response)
                           (al-return response)))))
                       empty-log)))
      (and (eq? (car result) 'ok)
           (equal? (cadr result) '(i-am 0))))))

;; --- read-caller returns sender's identity ---

(run-test "read-caller: object-to-object"
  (lambda ()
    (let ((result (run (al-create
                         ;; target: returns its caller's identity
                         '(lambda (msg)
                           (al-read-caller (lambda (caller)
                             (al-return caller))))
                         (lambda (target-id)
                           ;; sender: forwards to target when messaged
                           (al-create
                             `(lambda (msg)
                               (al-send ,target-id 'ping (lambda (r) (al-return r))))
                             (lambda (sender-id)
                               ;; top-level tells sender to go
                               (al-send sender-id 'go (lambda (caller-seen)
                                 (al-return (list caller-seen sender-id))))))))
                       empty-log)))
      (and (eq? (car result) 'ok)
           (let ((caller-seen (car (cadr result)))
                 (actual-sender (cadr (cadr result))))
             (eqv? caller-seen actual-sender))))))

(run-test "read-caller: top-level has no caller"
  (lambda ()
    (let ((result (run (al-read-caller (lambda (caller)
                         (al-return caller)))
                       empty-log)))
      (and (eq? (car result) 'ok)
           (eq? (cadr result) #f)))))

(run-test "read-caller: ownership check rejects wrong caller"
  (lambda ()
    (let ((result (run
                    ;; create owned object that only accepts messages from its owner
                    (al-create echo-behavior (lambda (owner-id)
                      (al-create
                        `(lambda (msg)
                          (al-read-caller (lambda (caller)
                            (if (eqv? caller ,owner-id)
                                (al-return 'accepted)
                                (al-fail (list 'unauthorized caller))))))
                        (lambda (owned-id)
                          ;; create a third object that tries to message the owned one
                          (al-create
                            `(lambda (msg)
                              (al-send ,owned-id 'intrude (lambda (r) (al-return r))))
                            (lambda (intruder-id)
                              (al-send intruder-id 'go (lambda (r)
                                (al-return r)))))))))
                    empty-log)))
      (and (eq? (car result) 'fail)
           (eq? (car (cadr result)) 'unauthorized)))))

;; --- Counter: state derived from message history ---

(define counter-behavior
  '(lambda (msg)
    (al-read-history (lambda (history)
      (let ((count (length (filter (lambda (m) (eq? m 'inc)) history))))
        (cond
          ((eq? msg 'get) (al-return count))
          ((eq? msg 'inc) (al-return 'ok))
          (else (al-fail (list 'unknown-message msg)))))))))

(run-test "counter: two increments then get"
  (lambda ()
    (let ((result (run (al-create counter-behavior (lambda (cid)
                         (al-send cid 'inc (lambda (_)
                           (al-send cid 'inc (lambda (_)
                             (al-send cid 'get (lambda (count)
                               (al-return count)))))))))
                       empty-log)))
      (and (eq? (car result) 'ok)
           (eqv? (cadr result) 2)))))

;; --- Fail aborts transaction ---

(run-test "fail triggers rollback"
  (lambda ()
    (let ((result (run (al-create echo-behavior (lambda (oid)
                         (al-send oid 'hello (lambda (_)
                           (al-fail 'something-went-wrong)))))
                       empty-log)))
      (and (eq? (car result) 'fail)
           (eq? (cadr result) 'something-went-wrong)))))

;; --- Send to nonexistent object fails ---

(run-test "referential integrity: send to nonexistent"
  (lambda ()
    (let ((result (run (al-send 999 'hello (lambda (_)
                         (al-return 'should-not-reach)))
                       empty-log)))
      (and (eq? (car result) 'fail)
           (equal? (cadr result) '(nonexistent-object 999))))))

;; --- Inter-object messaging ---

(run-test "inter-object messaging"
  (lambda ()
    (let ((result (run (al-create echo-behavior (lambda (b-id)
                         (al-create
                           `(lambda (msg)
                             (al-send ,b-id msg (lambda (response)
                               (al-return (list 'forwarded response)))))
                           (lambda (a-id)
                             (al-send a-id 'test (lambda (response)
                               (al-return response)))))))
                       empty-log)))
      (and (eq? (car result) 'ok)
           (equal? (cadr result) '(forwarded test))))))

;; --- Top-level sentinel identity ---

(run-test "top-level: sentinel identity and empty history"
  (lambda ()
    (let ((result (run (al-read-self (lambda (id)
                         (al-read-history (lambda (hist)
                           (al-return (list id hist))))))
                       empty-log)))
      (and (eq? (car result) 'ok)
           (equal? (cadr result) (list sentinel-id '()))))))

;; --- Persistence across transactions ---

(run-test "multi-transaction persistence"
  (lambda ()
    (let* (;; tx1: create counter, increment once
           (result1 (run (al-create counter-behavior (lambda (cid)
                           (al-send cid 'inc (lambda (_)
                             (al-return cid)))))
                         empty-log))
           (log1 (caddr result1))
           (counter-id (cadr result1))
           ;; tx2: increment again and read
           (result2 (run (al-send counter-id 'inc (lambda (_)
                           (al-send counter-id 'get (lambda (count)
                             (al-return count)))))
                         log1)))
      (and (eq? (car result2) 'ok)
           (eqv? (cadr result2) 2)))))

;; --- Rollback preserves log ---

(run-test "rollback preserves log"
  (lambda ()
    (let* (;; tx1: create an object
           (result1 (run (al-create echo-behavior (lambda (oid)
                           (al-return oid)))
                         empty-log))
           (log1 (caddr result1))
           ;; tx2: fails — log should be unchanged
           (result2 (run (al-fail 'abort) log1)))
      (and (eq? (car result2) 'fail)
           ;; log1 has 1 event, failed tx should not add another
           (eqv? (length log1) 1)))))

;; --- Create within behavior ---

(run-test "object creates another object"
  (lambda ()
    (let ((result (run (al-create
                         '(lambda (msg)
                           (al-create echo-behavior (lambda (child-id)
                             (al-send child-id msg (lambda (response)
                               (al-return (list 'child-said response)))))))
                         (lambda (parent-id)
                           (al-send parent-id 'hello (lambda (response)
                             (al-return response)))))
                       empty-log)))
      (and (eq? (car result) 'ok)
           (equal? (cadr result) '(child-said hello))))))

;; --- set-code: behavior mutation via history ---

(run-test "set-code: changes behavior"
  (lambda ()
    (let ((result (run
                    (al-create echo-behavior (lambda (oid)
                      ;; echo accepts anything — set-code goes into history
                      (al-send oid (list 'set-code counter-behavior) (lambda (_)
                        ;; now oid uses counter behavior (current-code finds set-code in history)
                        (al-send oid 'inc (lambda (_)
                          (al-send oid 'inc (lambda (_)
                            (al-send oid 'get (lambda (count)
                              (al-return count)))))))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (eqv? (cadr result) 2)))))

(run-test "set-code: immutable by default"
  (lambda ()
    (let ((result (run
                    (al-create counter-behavior (lambda (oid)
                      ;; counter doesn't handle set-code → else → al-fail
                      (al-send oid (list 'set-code echo-behavior) (lambda (_)
                        (al-return 'should-not-reach)))))
                    empty-log)))
      (eq? (car result) 'fail))))

(run-test "set-code: owner-controlled upgrade"
  (lambda ()
    (let ((result (run
                    ;; guarded object: accepts set-code only from sentinel (top-level)
                    (al-create
                      '(lambda (msg)
                        (al-read-caller (lambda (caller)
                          (cond
                            ((eq? msg 'ping) (al-return 'pong))
                            ((and (pair? msg) (eq? (car msg) 'set-code))
                             (if (eqv? caller sentinel-id)
                                 (al-return 'upgraded)
                                 (al-fail '(unauthorized-upgrade))))
                            (else (al-fail (list 'unknown msg)))))))
                      (lambda (guarded-id)
                        ;; top-level sends set-code — caller is sentinel → accepted
                        (al-send guarded-id (list 'set-code echo-behavior)
                          (lambda (r)
                            ;; verify behavior changed: echo returns message
                            (al-send guarded-id 'hello (lambda (r2)
                              (al-return (list r r2))))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (equal? (cadr result) '(upgraded hello))))))

(run-test "set-code: unauthorized upgrade rejected"
  (lambda ()
    (let ((result (run
                    ;; same guarded object
                    (al-create
                      '(lambda (msg)
                        (al-read-caller (lambda (caller)
                          (cond
                            ((eq? msg 'ping) (al-return 'pong))
                            ((and (pair? msg) (eq? (car msg) 'set-code))
                             (if (eqv? caller sentinel-id)
                                 (al-return 'upgraded)
                                 (al-fail '(unauthorized-upgrade))))
                            (else (al-fail (list 'unknown msg)))))))
                      (lambda (guarded-id)
                        ;; attacker forwards set-code to guarded — caller is attacker, not sentinel
                        (al-create
                          `(lambda (msg)
                            (al-send ,guarded-id (list 'set-code echo-behavior)
                              (lambda (r) (al-return r))))
                          (lambda (attacker-id)
                            (al-send attacker-id 'go (lambda (r) (al-return r)))))))
                    empty-log)))
      (and (eq? (car result) 'fail)
           (equal? (cadr result) '(unauthorized-upgrade))))))

(run-test "set-code: code inspection"
  (lambda ()
    (let* (;; object that only accepts lambda code
           (result1 (run
                      (al-create
                        '(lambda (msg)
                          (cond
                            ((and (pair? msg) (eq? (car msg) 'set-code))
                             (if (and (pair? (cadr msg)) (eq? (car (cadr msg)) 'lambda))
                                 (al-return 'accepted)
                                 (al-fail '(invalid-code))))
                            (else (al-return 'ok))))
                        (lambda (oid)
                          (al-send oid (list 'set-code '(lambda (msg) (al-return 'new)))
                            (lambda (r) (al-return r)))))
                      empty-log))
           ;; same object type, but send non-lambda data
           (result2 (run
                      (al-create
                        '(lambda (msg)
                          (cond
                            ((and (pair? msg) (eq? (car msg) 'set-code))
                             (if (and (pair? (cadr msg)) (eq? (car (cadr msg)) 'lambda))
                                 (al-return 'accepted)
                                 (al-fail '(invalid-code))))
                            (else (al-return 'ok))))
                        (lambda (oid)
                          (al-send oid (list 'set-code 42)
                            (lambda (r) (al-return r)))))
                      empty-log)))
      (and (eq? (car result1) 'ok)
           (eq? (cadr result1) 'accepted)
           (eq? (car result2) 'fail)
           (equal? (cadr result2) '(invalid-code))))))

(run-test "set-code: read-your-writes in transaction"
  (lambda ()
    (let ((result (run
                    (al-create echo-behavior (lambda (oid)
                      ;; set-code and use new behavior in same transaction
                      (al-send oid (list 'set-code counter-behavior) (lambda (_)
                        (al-send oid 'inc (lambda (_)
                          (al-send oid 'get (lambda (count)
                            (al-return count)))))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (eqv? (cadr result) 1)))))

(test-summary)
