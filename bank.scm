;;; bank.scm — Bank application built on the AL object system
;;;
;;; See BANK.md for the formal model this implements.

(load "al.scm")

;;; ============================================================
;;; Note
;;; ============================================================
;;; A denomination token with ownership tracking.
;;; owner(n) = initial-owner, overridden by last (set-owner x) in history.
;;; Retired notes reject all messages.

(define (note-derive-owner initial-owner history)
  (fold (lambda (msg owner)
          (if (and (pair? msg) (eq? (car msg) 'set-owner))
              (cadr msg)
              owner))
        initial-owner
        history))

(define (note-retired? history)
  (any (lambda (msg) (equal? msg '(retire))) history))

(define (make-note-behavior denom initial-owner)
  `(lambda (msg)
    (al-read-history (lambda (history)
      (al-read-caller (lambda (caller)
        (let ((owner (note-derive-owner ,initial-owner history)))
          (cond
            ((note-retired? history)
             (al-fail '(note-retired)))

            ((equal? msg '(get-owner))
             (al-return owner))

            ((equal? msg '(get-value))
             (if (eqv? caller owner)
                 (al-return ,denom)
                 (al-fail (list 'unauthorized 'get-value caller))))

            ((and (pair? msg) (eq? (car msg) 'set-owner))
             (if (eqv? caller owner)
                 (al-return 'ok)
                 (al-fail (list 'unauthorized 'set-owner caller))))

            ((equal? msg '(retire))
             (if (eqv? caller owner)
                 (al-return 'ok)
                 (al-fail (list 'unauthorized 'retire caller))))

            (else
             (al-fail (list 'unknown-note-message msg)))))))))))

;;; ============================================================
;;; Account
;;; ============================================================
;;; Owned by bank. Tracks notes via history.
;;; Only accepts messages from its bank (checked via read-caller).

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

;; Sum note values by querying each note
(define (account-sum-notes note-ids total)
  (if (null? note-ids)
      (al-return total)
      (al-send (car note-ids) '(get-value) (lambda (value)
        (account-sum-notes (cdr note-ids) (+ total value))))))

;; Find notes covering amount, retire them, return (total spent-ids)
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

;; Retire a list of notes, then continue with then-program
(define (account-retire-notes note-ids then-program)
  (if (null? note-ids)
      then-program
      (al-send (car note-ids) '(retire) (lambda (_)
        (account-retire-notes (cdr note-ids) then-program)))))

(define (make-account-behavior name bank-id)
  `(lambda (msg)
    (al-read-caller (lambda (caller)
      (if (not (eqv? caller ,bank-id))
          (al-fail (list 'unauthorized caller))
          (al-read-history (lambda (history)
            (let ((my-notes (account-derive-notes history)))
              (cond
                ((and (pair? msg) (eq? (car msg) 'add-note))
                 (al-return 'ok))

                ((and (pair? msg) (eq? (car msg) 'remove-note))
                 (al-return 'ok))

                ((equal? msg '(balance))
                 (account-sum-notes my-notes 0))

                ((and (pair? msg) (eq? (car msg) 'spend))
                 (let ((amount (cadr msg)))
                   (account-find-and-retire my-notes amount '() 0)))

                (else
                 (al-fail (list 'unknown-account-message msg))))))))))))

;;; ============================================================
;;; Bank
;;; ============================================================
;;; Singleton entry point. Tracks accounts via self-messaging.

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

;; Send (remove-note id) for each note, then continue with then-program
(define (bank-remove-notes account-id note-ids then-program)
  (if (null? note-ids)
      then-program
      (al-send account-id (list 'remove-note (car note-ids)) (lambda (_)
        (bank-remove-notes account-id (cdr note-ids) then-program)))))

;; Transfer helper: spend, remove, mint recipient note, mint change if needed
(define (bank-do-transfer from-id to-id amount)
  (al-send from-id (list 'spend amount) (lambda (spend-result)
    (let* ((total-spent (car spend-result))
           (spent-ids (cadr spend-result))
           (change (- total-spent amount)))
      (bank-remove-notes from-id spent-ids
        (al-create (make-note-behavior amount to-id) (lambda (to-note-id)
          (al-send to-id (list 'add-note to-note-id) (lambda (_)
            (if (> change 0)
                (al-create (make-note-behavior change from-id) (lambda (ch-id)
                  (al-send from-id (list 'add-note ch-id) (lambda (_)
                    (al-return 'ok)))))
                (al-return 'ok)))))))))))

(define bank-behavior
  '(lambda (msg)
    (cond
      ;; Self-record messages
      ((and (pair? msg) (eq? (car msg) 'record))
       (al-return 'ok))

      ;; Create account
      ((and (pair? msg) (eq? (car msg) 'create-account))
       (let ((name (cadr msg)))
         (al-read-self (lambda (self-id)
           (al-create (make-account-behavior name self-id) (lambda (account-id)
             (al-send self-id (list 'record 'account-created name account-id)
               (lambda (_) (al-return account-id)))))))))

      ;; Mint note
      ((and (pair? msg) (eq? (car msg) 'mint))
       (let ((denom (cadr msg))
             (account-name (caddr msg)))
         (al-read-history (lambda (history)
           (let ((account-id (bank-lookup-account account-name history)))
             (if (not account-id)
                 (al-fail (list 'unknown-account account-name))
                 (al-create (make-note-behavior denom account-id) (lambda (note-id)
                   (al-send account-id (list 'add-note note-id)
                     (lambda (_) (al-return note-id)))))))))))

      ;; Balance query
      ((and (pair? msg) (eq? (car msg) 'balance))
       (let ((account-name (cadr msg)))
         (al-read-history (lambda (history)
           (let ((account-id (bank-lookup-account account-name history)))
             (if (not account-id)
                 (al-fail (list 'unknown-account account-name))
                 (al-send account-id '(balance)
                   (lambda (total) (al-return total)))))))))

      ;; Transfer
      ((and (pair? msg) (eq? (car msg) 'transfer))
       (let ((from-name (cadr msg))
             (to-name (caddr msg))
             (amount (cadddr msg)))
         (al-read-history (lambda (history)
           (let ((from-id (bank-lookup-account from-name history))
                 (to-id (bank-lookup-account to-name history)))
             (if (or (not from-id) (not to-id))
                 (al-fail (list 'unknown-account from-name to-name))
                 (bank-do-transfer from-id to-id amount)))))))

      (else
       (al-fail (list 'unknown-bank-message msg))))))

;;; ============================================================
;;; Tests
;;; ============================================================

(set! test-count 0)
(set! pass-count 0)

(display "\nRunning bank tests...\n\n")

;; --- Setup: create bank, accounts, mint notes ---
;; Alice gets 5 + 10 = 15, Bob gets 3

(define setup-program
  (al-create bank-behavior (lambda (bank-id)
    (al-send bank-id '(create-account "Alice") (lambda (_)
      (al-send bank-id '(create-account "Bob") (lambda (_)
        (al-send bank-id '(mint 5 "Alice") (lambda (_)
          (al-send bank-id '(mint 10 "Alice") (lambda (_)
            (al-send bank-id '(mint 3 "Bob") (lambda (_)
              (al-return bank-id))))))))))))))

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
;; Bob -> Alice 12. Bob has (3, 7) = 10. Wait, Bob should have 10 total.
;; Let's transfer Bob -> Alice 5.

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
;; Note 4 (Alice's original 10-note) was retired in the first transfer.
;; Attempting to interact with it should fail.

(define retired-note-id 4)

(define retire-test-result
  (run (al-send retired-note-id '(get-owner) al-return) log8))

(run-test "retirement finality: retired note rejects messages"
  (lambda () (eq? (car retire-test-result) 'fail)))

;; --- Access control: direct message to account ---
;; Top-level (sentinel) tries to message an account directly.
;; Account should reject because caller != bank.

(define alice-account-id 1)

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
