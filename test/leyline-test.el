;;; leyline-test.el --- leyline's tests -*- lexical-binding: t -*-

(require 'ert)
(require 'leyline)

(defun leyline-test-end ()
  "End `leyline-test--command-loop'."
  (interactive))

(define-key global-map [leyline-test-end] #'leyline-test-end)

(defun leyline-test--command-loop ()
  "Let the command loop run the queued events."
  (condition-case nil (execute-kbd-macro [leyline-test-end]) ((quit user-error) nil)))

(defmacro leyline-test-in-buffer (text &rest body)
  "Run BODY in a selected buffer holding TEXT, with undo on."
  (declare (indent 1))
  `(let ((buffer (generate-new-buffer "*leyline-test*"))
         (leyline--history nil)
         (leyline--redo nil)
         (unread-command-events nil))
     (unwind-protect
         (save-window-excursion
           (switch-to-buffer buffer)
           (buffer-enable-undo)
           (insert ,text)
           (undo-boundary)
           ,@body)
       (kill-buffer buffer))))

(defun leyline-test--from-filter (fn)
  "Call FN from a timer, as a process filter would, and wait for it."
  (let ((done nil))
    (run-at-time 0 nil (lambda () (unwind-protect (funcall fn) (setq done t))))
    (while (not done) (accept-process-output nil 0.01))))

(ert-deftest leyline-run-is-one-step-in-every-buffer-it-changed ()
  (leyline-test-in-buffer "one"
    (let ((other (generate-new-buffer "*leyline-other*")))
      (unwind-protect
          (progn
            (with-current-buffer other (buffer-enable-undo) (insert "two") (undo-boundary))
            (leyline-run (lambda ()
                           (goto-char (point-max)) (insert " more")
                           (with-current-buffer other (goto-char (point-max)) (insert " more")))
                         #'ignore)
            (goto-char (point-min))
            (leyline-undo)
            (should (equal (buffer-string) "one"))
            (should (= (point) 4))
            (should (equal (with-current-buffer other (buffer-string)) "two"))
            (leyline-redo)
            (should (equal (buffer-string) "one more"))
            (should (equal (with-current-buffer other (buffer-string)) "two more")))
        (kill-buffer other)))))

(ert-deftest leyline-undo-refuses-after-typing ()
  (leyline-test-in-buffer "one"
    (leyline-run (lambda () (insert " more")) #'ignore)
    (insert "!")
    (should-error (leyline-undo) :type 'user-error)
    (should (equal (buffer-string) "one more!"))))

(ert-deftest leyline-undo-refuses-a-step-older-than-typing ()
  (leyline-test-in-buffer "one"
    (leyline-run (lambda () (goto-char (point-max)) (insert " A")) #'ignore)
    (goto-char (point-min))
    (insert "typed ")
    (leyline-run (lambda () (goto-char (point-max)) (insert " B")) #'ignore)
    (leyline-undo)
    (should (equal (buffer-string) "typed one A"))
    (should-error (leyline-undo) :type 'user-error)
    (should (equal (buffer-string) "typed one A"))))

(ert-deftest leyline-undo-replays-steps-in-turn-and-redo-them ()
  (leyline-test-in-buffer "one"
    (leyline-run (lambda () (goto-char (point-max)) (insert " A")) #'ignore)
    (leyline-run (lambda () (goto-char (point-max)) (insert " B")) #'ignore)
    (leyline-undo)
    (leyline-undo)
    (should (equal (buffer-string) "one"))
    (leyline-redo)
    (leyline-redo)
    (should (equal (buffer-string) "one A B"))))

(ert-deftest leyline-a-step-inside-a-run-is-part-of-it ()
  (leyline-test-in-buffer "one"
    (leyline-run (lambda ()
                   (insert " A")
                   (leyline-undoable nil (lambda () (insert " more"))))
                 #'ignore)
    (leyline-undo)
    (should (equal (buffer-string) "one"))
    (should-error (leyline-undo) :type 'user-error)))

(ert-deftest leyline-done-is-called-once-when-it-signals ()
  (leyline-test-in-buffer ""
    (let ((calls 0) (ran nil))
      (leyline-run (lambda () (leyline-call #'ignore (lambda (_) (cl-incf calls) (user-error "Oops"))))
                   (lambda (err) (setq ran (list err))))
      (leyline-test--command-loop)
      (should (= calls 1))
      (should ran))))

(ert-deftest leyline-a-call-a-run-queued-is-undone ()
  (leyline-test-in-buffer "one"
    (leyline-run (lambda () (leyline-call (lambda () (insert " call")))) #'ignore)
    (leyline-test--command-loop)
    (should (equal (buffer-string) "one call"))
    (leyline-undo)
    (should (equal (buffer-string) "one"))))

(ert-deftest leyline-a-change-undo-does-not-hold-is-no-step ()
  (leyline-test-in-buffer "one"
    (leyline-run (lambda () (insert " A")) #'ignore)
    (leyline-run (lambda () (let ((buffer-undo-list t)) (insert " X"))) #'ignore)
    (should-error (leyline-undo) :type 'user-error)
    (should (equal (buffer-string) "one A X"))))

(ert-deftest leyline-a-buffer-whose-process-ended-is-no-step ()
  (let ((log (generate-new-buffer "*leyline-log*")))
    (unwind-protect
        (leyline-test-in-buffer ""
          (with-current-buffer log (buffer-enable-undo) (insert "old transcript"))
          (let ((process (make-pipe-process :name "leyline-test" :buffer log :noquery t)))
            (leyline-run (lambda () (delete-process process)) #'ignore))
          (should-error (leyline-undo) :type 'user-error)
          (should (string-prefix-p "old transcript" (with-current-buffer log (buffer-string)))))
      (kill-buffer log))))

(ert-deftest leyline-an-edit-larger-than-the-undo-limit-is-undone-whole ()
  (leyline-test-in-buffer ""
    (let ((undo-limit 100) (undo-strong-limit 200) (undo-outer-limit 300)
          (big (make-string 5000 ?x)))
      (leyline-undoable (list (current-buffer))
                        (lambda ()
                          (dotimes (_ 50) (insert big) (garbage-collect))))
      (garbage-collect)
      (leyline-undo)
      (should (equal (buffer-string) "")))))

(ert-deftest leyline-an-edit-larger-than-the-undo-limit-is-redone-whole ()
  (leyline-test-in-buffer ""
    (let ((undo-limit 100) (undo-strong-limit 200) (undo-outer-limit 300)
          (big (make-string 5000 ?x)))
      (leyline-undoable (list (current-buffer))
                        (lambda () (dotimes (_ 50) (insert big) (undo-boundary))))
      (let ((gc-cons-threshold 1) (gc-cons-percentage 0.0)) (leyline-undo))
      (garbage-collect)
      (leyline-redo)
      (should (= (buffer-size) 250000)))))

(ert-deftest leyline-a-prompt-runs-before-what-waited-and-done-waits-for-it ()
  (leyline-test-in-buffer ""
    (let ((said nil) (done nil))
      (defalias 'leyline-test-said (lambda () (interactive) (push 'later said)))
      (define-key global-map [leyline-test-said] #'leyline-test-said)
      (leyline-test--from-filter
       (lambda ()
         (setq unread-command-events (list 'leyline-test-said))
         (leyline-run (lambda ()
                        (leyline-call (lambda () (push 'call said))))
                      (lambda (err) (setq done (list err))))))
      (should-not done)
      (leyline-test--command-loop)
      (should (equal (reverse said) '(call later)))
      (should (equal done '(nil))))))

(ert-deftest leyline-done-gets-the-error-of-a-call-it-queued ()
  (leyline-test-in-buffer ""
    (let ((done nil))
      (leyline-run (lambda () (leyline-call (lambda () (user-error "No"))))
                   (lambda (err) (setq done err)))
      (leyline-test--command-loop)
      (should (equal done '(user-error "No"))))))

(ert-deftest leyline-a-prompt-is-filled-and-quitting-it-calls-back-the-error ()
  (leyline-test-in-buffer ""
    (let* ((seen nil) (done 'waiting)
          (setup (lambda () (setq seen (minibuffer-contents)) (push ?\C-g unread-command-events))))
      (add-hook 'minibuffer-setup-hook setup 90)
      (unwind-protect
          (progn
            (leyline-prompt 'forward-char (lambda (err) (setq done (car err))))
            (leyline-test--command-loop))
        (remove-hook 'minibuffer-setup-hook setup))
      (should (equal seen "forward-char"))
      (should (memq done '(quit minibuffer-quit))))))

(ert-deftest leyline-call-with-text-types-the-text-at-the-prompt ()
  (leyline-test-in-buffer ""
    (let ((got nil))
      (defalias 'leyline-test-read (lambda (s) (interactive "sName: ") (setq got s)))
      (leyline-call-with-text 'leyline-test-read "foo bar")
      (leyline-test--command-loop)
      (should (equal got "foo bar")))))

(ert-deftest leyline-a-step-inside-a-prompt-is-part-of-the-one-around-it ()
  (leyline-test-in-buffer "one"
    (let ((hook (lambda ()
                  (with-current-buffer buffer
                    (leyline-run (lambda () (goto-char (point-max)) (insert " inner")) #'ignore))
                  (push ?\r unread-command-events))))
      (add-hook 'minibuffer-setup-hook hook)
      (unwind-protect
          (progn
            (leyline-run (lambda ()
                           (leyline-call (lambda ()
                                           (insert " outer")
                                           (read-from-minibuffer "x: "))))
                         #'ignore)
            (leyline-test--command-loop))
        (remove-hook 'minibuffer-setup-hook hook))
      (should (equal (buffer-string) "one outer inner"))
      (leyline-undo)
      (should (equal (buffer-string) "one"))
      (should (equal (cadr (should-error (leyline-undo) :type 'user-error)) "nothing to undo")))))

(defvar leyline-test--log nil)

(defun leyline-test-key ()
  "A key's command, which logs that it ran."
  (interactive)
  (push 'keys leyline-test--log))

(define-key global-map [leyline-test-key] #'leyline-test-key)

(ert-deftest leyline-done-waits-for-the-keys-a-run-queued ()
  (leyline-test-in-buffer ""
    (let ((leyline-test--log nil))
      (leyline-test--from-filter
       (lambda ()
         (leyline-run (lambda () (leyline-next 'leyline-test-key))
                      (lambda (_)
                        (push 'done leyline-test--log)
                        (leyline-run (lambda () (leyline-call (lambda () (push 'call leyline-test--log))))
                                     #'ignore)))))
      (leyline-test--command-loop)
      (should (equal (reverse leyline-test--log) '(keys done call))))))

(ert-deftest leyline-done-waits-for-a-call-a-call-queued ()
  (leyline-test-in-buffer ""
    (let ((log nil))
      (leyline-run (lambda () (leyline-call (lambda () (leyline-call (lambda () (push 'inner log))))))
                   (lambda (_) (push 'done log)))
      (leyline-test--command-loop)
      (should (equal (reverse log) '(inner done))))))

(ert-deftest leyline-done-hears-of-a-call-a-prefix-key-took ()
  (leyline-test-in-buffer ""
    (let ((done nil) (ran nil))
      (setq unread-command-events (list ?\C-x))
      (leyline-call (lambda () (setq ran t)) (lambda (err) (setq done (list err))))
      (leyline-test--command-loop)
      (should-not ran)
      (should (car done)))))

(defun leyline-test-reread ()
  "Read the next event and put it back, as `sit-for' does."
  (interactive)
  (push (cons t (read-event)) unread-command-events))

(define-key global-map [leyline-test-reread] #'leyline-test-reread)

(ert-deftest leyline-a-call-put-back-unread-runs-and-calls-done-once ()
  (leyline-test-in-buffer ""
    (let ((ran nil) (dones nil))
      (setq unread-command-events (list 'leyline-test-reread))
      (leyline-call (lambda () (setq ran t)) (lambda (err) (push err dones)))
      (leyline-test--command-loop)
      (should ran)
      (should (equal dones '(nil))))))

(ert-deftest leyline-an-undo-that-fails-partway-can-be-redone ()
  (leyline-test-in-buffer "one"
    (let ((other (generate-new-buffer "*leyline-other*")))
      (unwind-protect
          (progn
            (with-current-buffer other (buffer-enable-undo) (insert "two") (undo-boundary))
            (leyline-run (lambda ()
                           (insert " more")
                           (with-current-buffer other (insert " more")))
                         #'ignore)
            (with-current-buffer other (narrow-to-region 1 2))
            (should-error (leyline-undo))
            (with-current-buffer other (widen))
            (leyline-redo)
            (should (equal (buffer-string) "one more"))
            (should (equal (with-current-buffer other (buffer-string)) "two more")))
        (kill-buffer other)))))

(ert-deftest leyline-a-voice-event-reads-as-an-event ()
  (should (equal (event-basic-type (leyline-event 'leyline-call #'ignore)) 'leyline-call))
  (should (event-start (leyline-event 'leyline-call #'ignore))))

(ert-deftest leyline-loads-without-changing-anything ()
  (let ((out (with-output-to-string
               (call-process (expand-file-name invocation-name invocation-directory) nil standard-output nil
                             "-Q" "-batch" "-L" (file-name-directory (locate-library "leyline")) "-l" "leyline"
                             "--eval" "(prin1 (list (key-binding [leyline-call]) unread-command-events))"))))
    (should (equal (string-trim out) "(nil nil)"))))

(provide 'leyline-test)
;;; leyline-test.el ends here
