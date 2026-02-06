;;; mop.scm — Meta-Object Protocol on AL kernel
;;;
;;; Classes, slots, and dynamic method dispatch as conventions on
;;; the existing kernel. No changes to al.scm.

(load "al.scm")

;;; ============================================================
;;; Scheme-level helpers
;;; ============================================================

;; Derive slot value from instance history (last-write-wins)
(define (mop-slot-value name history)
  (fold (lambda (msg val)
          (if (and (pair? msg) (eq? (car msg) '_set-slot) (eq? (cadr msg) name))
              (caddr msg) val))
        #f history))

;; Collect slot defs from class history -> alist ((name . default) ...)
(define (mop-collect-slots history)
  (fold (lambda (msg slots)
          (if (and (pair? msg) (eq? (car msg) 'define-slot))
              (cons (cons (cadr msg) (caddr msg))
                    (filter (lambda (s) (not (eq? (car s) (cadr msg)))) slots))
              slots))
        '() history))

;; Merge: own slots override super slots
(define (mop-merge-slots super-slots own-slots)
  (append own-slots
          (filter (lambda (s) (not (assv (car s) own-slots))) super-slots)))

;; Find last method def in class history -> code or #f
(define (mop-find-method name history)
  (fold (lambda (msg found)
          (if (and (pair? msg) (eq? (car msg) 'define-method) (eq? (cadr msg) name))
              (caddr msg) found))
        #f history))

;; Initialize slots on new instance via sends from class
(define (mop-init-slots instance-id all-slots init-values continuation)
  (if (null? all-slots)
      continuation
      (let* ((slot-def (car all-slots))
             (name (car slot-def))
             (default (cdr slot-def))
             (init-pair (assoc name init-values))
             (value (if init-pair (cadr init-pair) default)))
        (al-send instance-id (list '_set-slot name value) (lambda (_)
          (mop-init-slots instance-id (cdr all-slots) init-values continuation))))))

;; Dispatch method call through class
(define (mop-dispatch class-id msg)
  (al-send class-id (list 'lookup (car msg)) (lambda (method-code)
    (if (not method-code)
        (al-fail (list 'no-such-method (car msg)))
        ((eval method-code) msg)))))

;; Call super method
(define (mop-super method-name msg)
  (al-read-self (lambda (self-id)
    (al-send self-id '(_get-class) (lambda (class-id)
      (al-send class-id '(get-superclass) (lambda (super-id)
        (if (not super-id)
            (al-fail '(no-superclass))
            (al-send super-id (list 'lookup method-name) (lambda (super-code)
              (if (not super-code)
                  (al-fail (list 'no-such-method method-name))
                  ((eval super-code) msg))))))))))))

;;; ============================================================
;;; Class behavior factory
;;; ============================================================
;;; (make-class-behavior superclass-id) -> Code
;;; Handles: define-slot, define-method, lookup, get-all-slots,
;;;          instantiate, get-superclass

(define (make-class-behavior superclass-id)
  `(lambda (msg)
    (cond
      ((and (pair? msg) (eq? (car msg) 'define-slot))
       (al-return 'ok))

      ((and (pair? msg) (eq? (car msg) 'define-method))
       (al-return 'ok))

      ((and (pair? msg) (eq? (car msg) 'lookup))
       (let ((method-name (cadr msg)))
         (al-read-history (lambda (history)
           (let ((method-code (mop-find-method method-name history)))
             (if method-code
                 (al-return method-code)
                 ,(if superclass-id
                      `(al-send ,superclass-id (list 'lookup method-name) al-return)
                      `(al-return #f))))))))

      ((equal? msg '(get-all-slots))
       (al-read-history (lambda (history)
         (let ((own-slots (mop-collect-slots history)))
           ,(if superclass-id
                `(al-send ,superclass-id '(get-all-slots) (lambda (super-slots)
                   (al-return (mop-merge-slots super-slots own-slots))))
                `(al-return own-slots))))))

      ((equal? msg '(get-superclass))
       (al-return ,(or superclass-id #f)))

      ((and (pair? msg) (eq? (car msg) 'instantiate))
       (let ((init-values (cdr msg)))
         (al-read-self (lambda (class-id)
           (al-send class-id '(get-all-slots) (lambda (all-slots)
             (al-create (make-instance-behavior class-id) (lambda (instance-id)
               (mop-init-slots instance-id all-slots init-values
                 (al-return instance-id))))))))))

      (else
       (al-fail (list 'unknown-class-message msg))))))

;;; ============================================================
;;; Instance behavior factory
;;; ============================================================
;;; (make-instance-behavior class-id) -> Code
;;; _set-slot: self or class only
;;; _get-class: self only
;;; All other messages: dispatch through class

(define (make-instance-behavior class-id)
  `(lambda (msg)
    (cond
      ((and (pair? msg) (eq? (car msg) '_set-slot))
       (al-read-caller (lambda (caller)
         (al-read-self (lambda (self-id)
           (if (or (eqv? caller self-id) (eqv? caller ,class-id))
               (al-return 'ok)
               (al-fail (list 'unauthorized '_set-slot caller))))))))

      ((equal? msg '(_get-class))
       (al-read-caller (lambda (caller)
         (al-read-self (lambda (self-id)
           (if (eqv? caller self-id)
               (al-return ,class-id)
               (al-fail (list 'unauthorized '_get-class caller))))))))

      (else
       (mop-dispatch ,class-id msg)))))

;;; ============================================================
;;; Convenience helpers
;;; ============================================================

(define (mop-define-class superclass-id slots methods k)
  (al-create (make-class-behavior superclass-id) (lambda (class-id)
    (mop-define-slots class-id slots
      (mop-define-methods class-id methods
        (k class-id))))))

(define (mop-define-slots class-id slots continuation)
  (if (null? slots)
      continuation
      (al-send class-id (list 'define-slot (caar slots) (cdar slots))
        (lambda (_) (mop-define-slots class-id (cdr slots) continuation)))))

(define (mop-define-methods class-id methods continuation)
  (if (null? methods)
      continuation
      (al-send class-id (list 'define-method (caar methods) (cdar methods))
        (lambda (_) (mop-define-methods class-id (cdr methods) continuation)))))

;;; ============================================================
;;; Tests
;;; ============================================================

(set! test-count 0)
(set! pass-count 0)

(display "\nRunning MOP tests...\n\n")

;; Reusable method codes

(define get-x-method
  '(lambda (msg)
     (al-read-history (lambda (history)
       (al-return (mop-slot-value 'x history))))))

(define set-x-method
  '(lambda (msg)
     (let ((value (cadr msg)))
       (al-read-self (lambda (self-id)
         (al-send self-id (list '_set-slot 'x value) (lambda (_)
           (al-return 'ok))))))))

(define greet-method
  '(lambda (msg) (al-return "hello")))

(define who-called-method
  '(lambda (msg)
     (al-read-caller (lambda (caller)
       (al-return caller)))))

;; --- Test 1: Create class with slots ---

(run-test "create class with slots"
  (lambda ()
    (let ((result (run
                    (al-create (make-class-behavior #f) (lambda (class-id)
                      (al-send class-id (list 'define-slot 'x 10) (lambda (_)
                        (al-send class-id (list 'define-slot 'y 20) (lambda (_)
                          (al-send class-id '(get-all-slots) (lambda (slots)
                            (al-return slots)))))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (= (length (cadr result)) 2)
           (= (cdr (assv 'x (cadr result))) 10)
           (= (cdr (assv 'y (cadr result))) 20)))))

;; --- Test 2: Create class with methods ---

(run-test "create class with methods"
  (lambda ()
    (let ((result (run
                    (al-create (make-class-behavior #f) (lambda (class-id)
                      (al-send class-id (list 'define-method 'greet greet-method)
                        (lambda (_)
                          (al-send class-id '(lookup greet) (lambda (code)
                            (al-return code)))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (equal? (cadr result) greet-method)))))

;; --- Test 3: Instantiate with defaults ---

(run-test "instantiate with defaults"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f
                      '((x . 42))
                      (list (cons 'get-x get-x-method))
                      (lambda (class-id)
                        (al-send class-id '(instantiate) (lambda (instance-id)
                          (al-send instance-id '(get-x) (lambda (val)
                            (al-return val)))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (eqv? (cadr result) 42)))))

;; --- Test 4: Instantiate with overrides ---

(run-test "instantiate with overrides"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f
                      '((x . 42))
                      (list (cons 'get-x get-x-method))
                      (lambda (class-id)
                        (al-send class-id '(instantiate (x 99)) (lambda (instance-id)
                          (al-send instance-id '(get-x) (lambda (val)
                            (al-return val)))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (eqv? (cadr result) 99)))))

;; --- Test 5: Method writes slot ---

(run-test "method writes slot"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f
                      '((x . 0))
                      (list (cons 'get-x get-x-method)
                            (cons 'set-x set-x-method))
                      (lambda (class-id)
                        (al-send class-id '(instantiate) (lambda (instance-id)
                          (al-send instance-id '(set-x 77) (lambda (_)
                            (al-send instance-id '(get-x) (lambda (val)
                              (al-return val)))))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (eqv? (cadr result) 77)))))

;; --- Test 6: _set-slot rejected from third party ---

(run-test "_set-slot rejected from third party"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f
                      '((x . 0))
                      '()
                      (lambda (class-id)
                        (al-send class-id '(instantiate) (lambda (instance-id)
                          (al-create
                            `(lambda (msg)
                              (al-send ,instance-id (list '_set-slot 'x 999) (lambda (r)
                                (al-return r))))
                            (lambda (intruder-id)
                              (al-send intruder-id 'go (lambda (r)
                                (al-return r)))))))))
                    empty-log)))
      (and (eq? (car result) 'fail)
           (eq? (car (cadr result)) 'unauthorized)))))

;; --- Test 7: _get-class rejected externally ---

(run-test "_get-class rejected externally"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f '() '()
                      (lambda (class-id)
                        (al-send class-id '(instantiate) (lambda (instance-id)
                          (al-send instance-id '(_get-class) (lambda (r)
                            (al-return r)))))))
                    empty-log)))
      (and (eq? (car result) 'fail)
           (eq? (car (cadr result)) 'unauthorized)))))

;; --- Test 8: Method dispatch ---

(run-test "method dispatch"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f '()
                      (list (cons 'greet greet-method))
                      (lambda (class-id)
                        (al-send class-id '(instantiate) (lambda (instance-id)
                          (al-send instance-id '(greet) (lambda (val)
                            (al-return val)))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (equal? (cadr result) "hello")))))

;; --- Test 9: Method accesses caller ---

(run-test "method accesses caller"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f '()
                      (list (cons 'who-called who-called-method))
                      (lambda (class-id)
                        (al-send class-id '(instantiate) (lambda (instance-id)
                          (al-create
                            `(lambda (msg)
                              (al-send ,instance-id '(who-called) (lambda (r)
                                (al-return r))))
                            (lambda (proxy-id)
                              (al-send proxy-id 'go (lambda (caller-seen)
                                (al-return (list caller-seen proxy-id))))))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (eqv? (car (cadr result)) (cadr (cadr result)))))))

;; --- Test 10: Inheritance: method lookup ---

(run-test "inheritance: method lookup"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f '()
                      (list (cons 'greet greet-method))
                      (lambda (super-id)
                        (mop-define-class super-id '() '()
                          (lambda (sub-id)
                            (al-send sub-id '(instantiate) (lambda (instance-id)
                              (al-send instance-id '(greet) (lambda (val)
                                (al-return val)))))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (equal? (cadr result) "hello")))))

;; --- Test 11: Inheritance: slot inheritance ---

(run-test "inheritance: slot inheritance"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f
                      '((x . 10))
                      (list (cons 'get-x get-x-method))
                      (lambda (super-id)
                        (mop-define-class super-id
                          '((y . 20))
                          (list (cons 'get-y
                            '(lambda (msg)
                               (al-read-history (lambda (history)
                                 (al-return (mop-slot-value 'y history)))))))
                          (lambda (sub-id)
                            (al-send sub-id '(instantiate) (lambda (instance-id)
                              (al-send instance-id '(get-x) (lambda (vx)
                                (al-send instance-id '(get-y) (lambda (vy)
                                  (al-return (list vx vy))))))))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (equal? (cadr result) '(10 20))))))

;; --- Test 12: Inheritance: method override ---

(run-test "inheritance: method override"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f '()
                      (list (cons 'greet greet-method))
                      (lambda (super-id)
                        (mop-define-class super-id '()
                          (list (cons 'greet '(lambda (msg) (al-return "hi from sub"))))
                          (lambda (sub-id)
                            (al-send sub-id '(instantiate) (lambda (instance-id)
                              (al-send instance-id '(greet) (lambda (val)
                                (al-return val)))))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (equal? (cadr result) "hi from sub")))))

;; --- Test 13: Dynamic method addition ---

(run-test "dynamic method addition"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f '() '()
                      (lambda (class-id)
                        (al-send class-id '(instantiate) (lambda (instance-id)
                          (al-send class-id (list 'define-method 'greet greet-method)
                            (lambda (_)
                              (al-send instance-id '(greet) (lambda (val)
                                (al-return val)))))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (equal? (cadr result) "hello")))))

;; --- Test 14: Unknown method fails ---

(run-test "unknown method fails"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f '() '()
                      (lambda (class-id)
                        (al-send class-id '(instantiate) (lambda (instance-id)
                          (al-send instance-id '(nonexistent) (lambda (val)
                            (al-return val)))))))
                    empty-log)))
      (and (eq? (car result) 'fail)
           (equal? (cadr result) '(no-such-method nonexistent))))))

;; --- Test 15: mop-super call ---

(run-test "mop-super call"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f '()
                      (list (cons 'greet '(lambda (msg) (al-return "hello from super"))))
                      (lambda (super-id)
                        (mop-define-class super-id '()
                          (list (cons 'greet
                            '(lambda (msg)
                               (al-bind (mop-super 'greet msg) (lambda (super-result)
                                 (al-return (list 'extended super-result)))))))
                          (lambda (sub-id)
                            (al-send sub-id '(instantiate) (lambda (instance-id)
                              (al-send instance-id '(greet) (lambda (val)
                                (al-return val)))))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (equal? (cadr result) '(extended "hello from super"))))))

;; --- Test 16: get-superclass ---

(run-test "get-superclass"
  (lambda ()
    (let ((result (run
                    (mop-define-class #f '() '()
                      (lambda (super-id)
                        (mop-define-class super-id '() '()
                          (lambda (sub-id)
                            (al-send sub-id '(get-superclass) (lambda (parent)
                              (al-send super-id '(get-superclass) (lambda (root-parent)
                                (al-return (list parent root-parent))))))))))
                    empty-log)))
      (and (eq? (car result) 'ok)
           (eqv? (car (cadr result)) 0)
           (eqv? (cadr (cadr result)) #f)))))

(test-summary)
