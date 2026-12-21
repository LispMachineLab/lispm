;;;; Native scheduler regression suite. SPDX-License-Identifier: AGPL-3.0-or-later
(require :asdf)
(push (uiop:getcwd) asdf:*central-registry*)
(asdf:load-system "lispm-kernel/test")
(in-package #:lispm-kernel/test)
(when (uiop:getenv "RMR_OFFLINE")
  ;; The upstream socket server binds in a separate thread and aborts SBCL on EPERM.
  (uiop:quit (if (run-tests (remove-if (lambda (name) (uiop:string-prefix-p "AGENT-" (symbol-name name)))
                                       (reverse *tests*))) 0 1)))
(setf *tests* nil)

(deftest native-graph ()
  (with-kernel (k c)
    (send k "(submit 1 wait (:milliseconds 40))"
          "(submit 2 echo 2 :parent 1)"
          "(submit 3 echo 3 :dependencies (1))"
          "(submit 4 echo 4 :dependencies (2 3))"
          "(submit 5 echo 5 :dependencies (6))"
          "(submit 6 echo 6 :dependencies (6))"
          "(submit 7 echo 7 :owner 1 :parent 1)"
          "(submit 8 wait (:milliseconds 50 :fail \"x\"))"
          "(submit 9 echo 9 :parent 8)"
          "(submit 10 echo 10 :parent 9)")
    (let ((m (answered c 1 2 3 4 5 6 7 8 9 10)))
      (is (= 10 (length m)))
      (dolist (i '(2 3))
        (is (< (position (done-of 1 m) m) (position (done-of i m) m) (position (done-of 4 m) m))))
      (is (equal (done-of 4 m) '(:done 4 :success 4)))
      (dolist (i '(5 6)) (is (eq :cycle (fourth (done-of i m)))))
      (is (eq :rejected (third (done-of 7 m))))
      (dolist (i '(9 10)) (is (eq :dependency-failed (fourth (done-of i m))))))
    (send k "(submit 11 echo 11 :parent 4)" "(submit 12 echo 12 :parent 8)")
    (is (eq :success (third (done-of 11 (answered c 11)))))
    (is (eq :dependency-failed (fourth (done-of 12 (answered c 12)))))))

(deftest native-budget-deadlines ()
  (with-kernel (k c :io-workers 1)
    ;; Wait for dispatch. If the sole worker is still starting, the
    ;; shorter TTL legitimately gives job 2 the first slot.
    (send k "(submit 1 wait (:chunks 1 :milliseconds 5000) :cost 254 :ttl 150)")
    (is (member '(:chunk 1 0) (await c #'identity) :test #'equal))
    (send k "(submit 2 wait nil :ttl 30)"
          "(submit 3 echo 3 :parent 1 :ttl 45)"
          "(submit 4 echo 4 :owner 4)")
    (let ((m (answered c 1 2 3 4)))
      (is (eq :capacity (fourth (done-of 4 m))))
      (dolist (i '(1 2 3)) (is (eq :timeout (third (done-of i m))))))
    (is (= 0 (getf (lispm-kernel:kernel-stats k) :credits)))
    (send k "(submit 5 exec nil :retries 1)" "(submit 6 echo 6 :cost -1)")
    (is (eq :unsafe-retry (fourth (done-of 5 (answered c 5)))))
    (is (eq :malformed (fourth (done-of 6 (answered c 6)))))))

(deftest native-fairness ()
  (with-kernel (k c :io-workers 1)
    (send k "(submit 1 wait (:milliseconds 450))" "(submit 2 wait nil :priority -1)")
    (sleep 0.25)
    (send k "(submit 3 wait nil :priority 1)" "(submit 4 wait nil :priority 50)")
    (is (equal '(1 4 2 3) (mapcar #'second (answered c 1 2 3 4))))))

(deftest native-worker-loss ()
  (with-kernel (k c :io-workers 1)
    (send k "(submit 1 wait (:chunks 1 :milliseconds 5000))")
    (is (await c #'identity))
    (let ((start (get-internal-real-time)))
      (sb-thread:terminate-thread
       (find-if (lambda (w) (search "io worker" (sb-thread:thread-name w)))
                (lispm-kernel::kernel-workers k)))
      (send k "(submit 2 wait nil)")
      (let ((m (answered c 1 2)))
        (is (equal '(:done 1 :failed :worker-lost) (done-of 1 m)))
        (is (eq :success (third (done-of 2 m))))
        (is (= 1 (getf (lispm-kernel:kernel-stats k) :worker-restarts)))
        (format t "Worker recovery to completion ~F ms~%"
                (/ (* 1000 (- (get-internal-real-time) start)) internal-time-units-per-second))))))

(deftest native-retry ()
  (let ((original (gethash :echo lispm-kernel::*jobs*)) (calls 0))
    (unwind-protect
         (progn
           (setf (gethash :echo lispm-kernel::*jobs*)
                 (lispm-kernel::make-job :echo :cpu (lambda (x) (if (= (incf calls) 1) (error "once") x))))
           (with-kernel (k c)
             (send k "(submit 1 echo 42 :retries 1)")
             (is (equal '(:done 1 :success 42) (done-of 1 (answered c 1))))
             (is (= 2 calls))))
      (setf (gethash :echo lispm-kernel::*jobs*) original))))
(deftest native-recovery-budget ()
  ;; This is a disposable SBCL test image. One replacement, then fail the pool.
  (sb-posix:setenv "LISPM_WORKER_RESTARTS" "1" 1)
  (with-kernel (k c :io-workers 1)
    (dolist (id '(1 2))
      (send k (format nil "(submit ~D wait (:chunks 1 :milliseconds 5000))" id))
      (is (await c (lambda (events) (member (list :chunk id 0) events :test #'equal))))
      (sb-thread:terminate-thread
       (find-if (lambda (w) (search "io" (sb-thread:thread-name w) :test #'char-equal))
                (lispm-kernel::kernel-workers k)))
      (is (eq :worker-lost (fourth (done-of id (answered c id))))))
    (send k "(submit 3 wait nil)" "(submit 4 echo 4)")
    (let ((events (answered c 3 4)))
      (is (eq :pool-offline (fourth (done-of 3 events))))
      (is (eq :success (third (done-of 4 events))))
      (is (= 1 (getf (lispm-kernel:kernel-stats k) :worker-restarts))))))
(uiop:quit (if (run-tests) 0 1))
