;;; bank-mop.scm — Bank application rewritten using MOP
;;;
;;; Same scenarios as bank.scm, validating the MOP design.

(load "mop.scm")

;;; ============================================================
;;; Bank helper functions (same logic as bank.scm)
;;; ============================================================

(define (bank-lookup-account name history)
  (let loop ((msgs history))
    (if (null? msgs)
        #f
        (let ((msg (car msgs)))
          (if (and (pair? msg)
                   (>= (length msg) 4)
                   (eq? (car msg) 'record)
                   (eq? (cadr msg) 'account-created)
                   (equal? (caddr msg) name))
              (cadddr msg)
              (loop (cdr msgs)))))))

(define (bank-remove-notes account-id note-ids then-program)
  (if (null? note-ids)
      then-program
      (al-send account-id (list 'remove-note (car note-ids)) (lambda (_)
        (bank-remove-notes account-id (cdr note-ids) then-program)))))

(define (account-derive-notes history)
  (fold (lambda (msg notes)
          (cond
            ((and (pair? msg) (eq? (car msg) 'add-note))
             (cons (cadr msg) notes))
            ((and (pair? msg) (eq? (car msg) 'remove-note))
             (delete (cadr msg) notes eqv?))
            (else notes)))
        '()
        history))

(define (account-sum-notes note-ids total)
  (if (null? note-ids)
      (al-return total)
      (al-send (car note-ids) '(get-value) (lambda (value)
        (account-sum-notes (cdr note-ids) (+ total value))))))

(define (account-find-and-retire remaining amount selected total)
  (if (>= total amount)
      (account-retire-notes selected
        (al-return (list total (reverse selected))))
      (if (null? remaining)
          (al-fail (list 'insufficient-funds total amount))
          (al-send (car remaining) '(get-value) (lambda (value)
            (account-find-and-retire
              (cdr remaining) amount
              (cons (car remaining) selected)
              (+ total value)))))))

(define (account-retire-notes note-ids then-program)
  (if (null? note-ids)
      then-program
      (al-send (car note-ids) '(retire) (lambda (_)
        (account-retire-notes (cdr note-ids) then-program)))))

;; MOP transfer helper: uses note-class to create new notes
(define (bank-mop-do-transfer from-id to-id amount note-class)
  (al-send from-id (list 'spend amount) (lambda (spend-result)
    (let* ((total-spent (car spend-result))
           (spent-ids (cadr spend-result))
           (change (- total-spent amount)))
      (bank-remove-notes from-id spent-ids
        (al-send note-class
          (list 'instantiate (list 'denom amount) (list 'owner to-id) (list 'retired #f))
          (lambda (to-note-id)
            (al-send to-id (list 'add-note to-note-id) (lambda (_)
              (if (> change 0)
                  (al-send note-class
                    (list 'instantiate (list 'denom change) (list 'owner from-id) (list 'retired #f))
                    (lambda (ch-id)
                      (al-send from-id (list 'add-note ch-id) (lambda (_)
                        (al-return 'ok)))))
                  (al-return 'ok)))))))))))

;;; ============================================================
;;; Note method codes
;;; ============================================================

(define note-get-owner-method
  '(lambda (msg)
     (al-read-history (lambda (history)
       (if (mop-slot-value 'retired history)
           (al-fail '(note-retired))
           (al-return (mop-slot-value 'owner history)))))))

(define note-get-value-method
  '(lambda (msg)
     (al-read-history (lambda (history)
       (if (mop-slot-value 'retired history)
           (al-fail '(note-retired))
           (al-read-caller (lambda (caller)
             (let ((owner (mop-slot-value 'owner history)))
               (if (eqv? caller owner)
                   (al-return (mop-slot-value 'denom history))
                   (al-fail (list 'unauthorized 'get-value caller)))))))))))

(define note-set-owner-method
  '(lambda (msg)
     (al-read-history (lambda (history)
       (if (mop-slot-value 'retired history)
           (al-fail '(note-retired))
           (al-read-caller (lambda (caller)
             (let ((owner (mop-slot-value 'owner history)))
               (if (eqv? caller owner)
                   (al-read-self (lambda (self-id)
                     (al-send self-id (list '_set-slot 'owner (cadr msg)) (lambda (_)
                       (al-return 'ok)))))
                   (al-fail (list 'unauthorized 'set-owner caller)))))))))))

(define note-retire-method
  '(lambda (msg)
     (al-read-history (lambda (history)
       (if (mop-slot-value 'retired history)
           (al-fail '(note-retired))
           (al-read-caller (lambda (caller)
             (let ((owner (mop-slot-value 'owner history)))
               (if (eqv? caller owner)
                   (al-read-self (lambda (self-id)
                     (al-send self-id (list '_set-slot 'retired #t) (lambda (_)
                       (al-return 'ok)))))
                   (al-fail (list 'unauthorized 'retire caller)))))))))))

;;; ============================================================
;;; Account method codes
;;; ============================================================

(define account-add-note-method
  '(lambda (msg)
     (al-read-caller (lambda (caller)
       (al-read-history (lambda (history)
         (let ((bank-id (mop-slot-value 'bank-id history)))
           (if (not (eqv? caller bank-id))
               (al-fail (list 'unauthorized caller))
               (al-return 'ok)))))))))

(define account-remove-note-method
  '(lambda (msg)
     (al-read-caller (lambda (caller)
       (al-read-history (lambda (history)
         (let ((bank-id (mop-slot-value 'bank-id history)))
           (if (not (eqv? caller bank-id))
               (al-fail (list 'unauthorized caller))
               (al-return 'ok)))))))))

(define account-balance-method
  '(lambda (msg)
     (al-read-caller (lambda (caller)
       (al-read-history (lambda (history)
         (let ((bank-id (mop-slot-value 'bank-id history)))
           (if (not (eqv? caller bank-id))
               (al-fail (list 'unauthorized caller))
               (let ((my-notes (account-derive-notes history)))
                 (account-sum-notes my-notes 0))))))))))

(define account-spend-method
  '(lambda (msg)
     (al-read-caller (lambda (caller)
       (al-read-history (lambda (history)
         (let ((bank-id (mop-slot-value 'bank-id history)))
           (if (not (eqv? caller bank-id))
               (al-fail (list 'unauthorized caller))
               (let ((amount (cadr msg))
                     (my-notes (account-derive-notes history)))
                 (account-find-and-retire my-notes amount '() 0))))))))))

;;; ============================================================
;;; Bank method codes
;;; ============================================================

(define bank-record-method
  '(lambda (msg) (al-return 'ok)))

(define bank-create-account-method
  '(lambda (msg)
     (let ((name (cadr msg)))
       (al-read-self (lambda (self-id)
         (al-read-history (lambda (history)
           (let ((account-class (mop-slot-value 'account-class history)))
             (al-send account-class
               (list 'instantiate (list 'bank-id self-id) (list 'name name))
               (lambda (account-id)
                 (al-send self-id (list 'record 'account-created name account-id)
                   (lambda (_) (al-return account-id)))))))))))))

(define bank-mint-method
  '(lambda (msg)
     (let ((denom (cadr msg))
           (account-name (caddr msg)))
       (al-read-history (lambda (history)
         (let ((account-id (bank-lookup-account account-name history))
               (note-class (mop-slot-value 'note-class history)))
           (if (not account-id)
               (al-fail (list 'unknown-account account-name))
               (al-send note-class
                 (list 'instantiate
                   (list 'denom denom) (list 'owner account-id) (list 'retired #f))
                 (lambda (note-id)
                   (al-send account-id (list 'add-note note-id)
                     (lambda (_) (al-return note-id))))))))))))

(define bank-balance-method
  '(lambda (msg)
     (let ((account-name (cadr msg)))
       (al-read-history (lambda (history)
         (let ((account-id (bank-lookup-account account-name history)))
           (if (not account-id)
               (al-fail (list 'unknown-account account-name))
               (al-send account-id '(balance)
                 (lambda (total) (al-return total))))))))))

(define bank-transfer-method
  '(lambda (msg)
     (let ((from-name (cadr msg))
           (to-name (caddr msg))
           (amount (cadddr msg)))
       (al-read-history (lambda (history)
         (let ((from-id (bank-lookup-account from-name history))
               (to-id (bank-lookup-account to-name history))
               (note-class (mop-slot-value 'note-class history)))
           (if (or (not from-id) (not to-id))
               (al-fail (list 'unknown-account from-name to-name))
               (bank-mop-do-transfer from-id to-id amount note-class))))))))

;;; ============================================================
;;; Tests
;;; ============================================================

(set! test-count 0)
(set! pass-count 0)

(display "\nRunning MOP bank tests...\n\n")

;; --- Setup: create classes, bank, accounts, mint notes ---
;; Alice gets 5 + 10 = 15, Bob gets 3

(define setup-program
  ;; Create Note class
  (mop-define-class #f
    '((denom . 0) (owner . #f) (retired . #f))
    (list (cons 'get-owner note-get-owner-method)
          (cons 'get-value note-get-value-method)
          (cons 'set-owner note-set-owner-method)
          (cons 'retire note-retire-method))
    (lambda (note-class-id)
      ;; Create Account class
      (mop-define-class #f
        '((bank-id . #f) (name . ""))
        (list (cons 'add-note account-add-note-method)
              (cons 'remove-note account-remove-note-method)
              (cons 'balance account-balance-method)
              (cons 'spend account-spend-method))
        (lambda (account-class-id)
          ;; Create Bank class
          (mop-define-class #f
            '((note-class . #f) (account-class . #f))
            (list (cons 'record bank-record-method)
                  (cons 'create-account bank-create-account-method)
                  (cons 'mint bank-mint-method)
                  (cons 'balance bank-balance-method)
                  (cons 'transfer bank-transfer-method))
            (lambda (bank-class-id)
              ;; Instantiate bank with class references
              (al-send bank-class-id
                (list 'instantiate
                  (list 'note-class note-class-id)
                  (list 'account-class account-class-id))
                (lambda (bank-id)
                  ;; Create accounts and mint notes
                  (al-send bank-id '(create-account "Alice") (lambda (_)
                    (al-send bank-id '(create-account "Bob") (lambda (_)
                      (al-send bank-id '(mint 5 "Alice") (lambda (_)
                        (al-send bank-id '(mint 10 "Alice") (lambda (_)
                          (al-send bank-id '(mint 3 "Bob") (lambda (_)
                            (al-return bank-id))))))))))))))))))))

(define setup-result (run setup-program empty-log))
(define bank-id (cadr setup-result))
(define log0 (caddr setup-result))

(run-test "setup succeeds"
  (lambda () (eq? (car setup-result) 'ok)))

;; --- Balance queries ---

(define bal-alice-result (run (al-send bank-id '(balance "Alice") al-return) log0))
(define log1 (caddr bal-alice-result))

(run-test "initial balance Alice = 15"
  (lambda ()
    (and (eq? (car bal-alice-result) 'ok)
         (eqv? (cadr bal-alice-result) 15))))

(define bal-bob-result (run (al-send bank-id '(balance "Bob") al-return) log1))
(define log2 (caddr bal-bob-result))

(run-test "initial balance Bob = 3"
  (lambda ()
    (and (eq? (car bal-bob-result) 'ok)
         (eqv? (cadr bal-bob-result) 3))))

;; --- Transfer with change ---
;; Alice -> Bob 7. Alice has (10, 5). Greedy picks 10 first. Change = 3.

(define xfer1-result
  (run (al-send bank-id '(transfer "Alice" "Bob" 7) al-return) log2))
(define log3 (caddr xfer1-result))

(run-test "transfer Alice -> Bob 7 succeeds"
  (lambda () (eq? (car xfer1-result) 'ok)))

(define bal-alice-after (run (al-send bank-id '(balance "Alice") al-return) log3))
(define log4 (caddr bal-alice-after))

(run-test "post-transfer balance Alice = 8"
  (lambda ()
    (and (eq? (car bal-alice-after) 'ok)
         (eqv? (cadr bal-alice-after) 8))))

(define bal-bob-after (run (al-send bank-id '(balance "Bob") al-return) log4))
(define log5 (caddr bal-bob-after))

(run-test "post-transfer balance Bob = 10"
  (lambda ()
    (and (eq? (car bal-bob-after) 'ok)
         (eqv? (cadr bal-bob-after) 10))))

;; --- Transfer combining multiple notes ---

(define xfer2-result
  (run (al-send bank-id '(transfer "Bob" "Alice" 5) al-return) log5))
(define log6 (caddr xfer2-result))

(run-test "transfer Bob -> Alice 5 succeeds"
  (lambda () (eq? (car xfer2-result) 'ok)))

(define bal-alice-after2 (run (al-send bank-id '(balance "Alice") al-return) log6))
(define log7 (caddr bal-alice-after2))

(run-test "balance Alice = 13 after second transfer"
  (lambda ()
    (and (eq? (car bal-alice-after2) 'ok)
         (eqv? (cadr bal-alice-after2) 13))))

(define bal-bob-after2 (run (al-send bank-id '(balance "Bob") al-return) log7))
(define log8 (caddr bal-bob-after2))

(run-test "balance Bob = 5 after second transfer"
  (lambda ()
    (and (eq? (car bal-bob-after2) 'ok)
         (eqv? (cadr bal-bob-after2) 5))))

;; --- Value conservation ---

(run-test "value conservation: total = 18 throughout"
  (lambda ()
    (let ((total (+ (cadr bal-alice-after2) (cadr bal-bob-after2))))
      (eqv? total 18))))

;; --- Insufficient funds ---

(define xfer-fail-result
  (run (al-send bank-id '(transfer "Alice" "Bob" 100) al-return) log8))

(run-test "insufficient funds: transfer fails"
  (lambda () (eq? (car xfer-fail-result) 'fail)))

;; --- Retirement finality ---
;; Note 7 (Alice's 10-note) was retired in the first transfer.

(define retired-note-id 7)

(define retire-test-result
  (run (al-send retired-note-id '(get-owner) al-return) log8))

(run-test "retirement finality: retired note rejects messages"
  (lambda () (eq? (car retire-test-result) 'fail)))

;; --- Access control: direct message to account ---
;; Top-level (sentinel) tries to message an account directly.

(define alice-account-id 4)

(define unauth-result
  (run (al-send alice-account-id '(balance) al-return) log8))

(run-test "access control: direct account access rejected"
  (lambda ()
    (and (eq? (car unauth-result) 'fail)
         (eq? (car (cadr unauth-result)) 'unauthorized))))

;; --- Unknown account ---

(define unknown-result
  (run (al-send bank-id '(balance "Charlie") al-return) log0))

(run-test "unknown account fails"
  (lambda () (eq? (car unknown-result) 'fail)))

;; --- Exact transfer (no change) ---

(define xfer-exact-result
  (run (al-send bank-id '(transfer "Bob" "Alice" 5) al-return) log8))

(run-test "exact transfer (no change) succeeds"
  (lambda () (eq? (car xfer-exact-result) 'ok)))

(define log-final (caddr xfer-exact-result))

(define bal-alice-final (run (al-send bank-id '(balance "Alice") al-return) log-final))
(define bal-bob-final (run (al-send bank-id '(balance "Bob") al-return) log-final))

(run-test "final balance Alice = 18 after exact transfer"
  (lambda ()
    (and (eq? (car bal-alice-final) 'ok)
         (eqv? (cadr bal-alice-final) 18))))

(run-test "final balance Bob = 0 after exact transfer"
  (lambda ()
    (and (eq? (car bal-bob-final) 'ok)
         (eqv? (cadr bal-bob-final) 0))))

(test-summary)
