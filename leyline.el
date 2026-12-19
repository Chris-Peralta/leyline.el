;;; leyline.el --- Run commands from outside the command loop as typed ones run -*- lexical-binding: t -*-

;; SPDX-License-Identifier: AGPL-3.0-or-later
;; Version: 0.1.0
;; Package-Requires: ((emacs "30.1"))
;; URL: https://github.com/Chris-Peralta/leyline.el

;;; Commentary:

;; A command that arrives from outside the command loop (from a voice
;; engine's process filter, a timer or a server) runs badly as a plain
;; function call: a prompt it opens blocks, what it queues races what
;; waits, and Emacs's undo takes it apart.  leyline runs it well:
;; - `leyline-run' runs it as one undo step in every buffer it changed,
;;   and calls back once any prompt or call it queued has run;
;; - `leyline-call', `leyline-prompt' and `leyline-call-with-text' queue
;;   what must run as a command for the command loop, ahead of what
;;   waits, and call back once it ran;
;; - `leyline-next' queues events ahead of what waits;
;; - `leyline-undoable' makes an edit one undo step over several
;;   buffers, which `leyline-undo' and `leyline-redo' replay.
;; See README.md.

;;; Code:

(require 'cl-lib)

(defgroup leyline nil "Commands from outside the command loop." :group 'convenience)

;;;; Events

;;;###autoload
(defun leyline-event (type &rest data)
  "Return an event of TYPE carrying DATA, in simulacrum's shape (TYPE nil
nil (DATA)), so `describe-key' reads it."
  (list type nil nil (list data)))

(defvar leyline--queued nil
  "Non-nil while `leyline-run' runs.")

(defvar leyline--waiting nil
  "While `leyline-run' runs, the events that waited when it started:
what it queues goes ahead of them.")

(defvar leyline--pending nil
  "While `leyline-run' runs, a function giving a callback for one more
call it waits for.")

(defun leyline--ahead (events)
  "Queue EVENTS after those queued before them, ahead of those that
waited when the running command started, and out of keyboard macros.
Return them as queued."
  (let* ((events (mapcar (lambda (e) (cons 'no-record e)) events))
         (n (length leyline--waiting))
         (at (or (and leyline--waiting
                      (cl-loop for tail on unread-command-events for i from 0
                               when (and (>= (length tail) n) (cl-every #'eq (take n tail) leyline--waiting))
                               return i))
                 (length unread-command-events))))
    (setq unread-command-events (append (take at unread-command-events)
                                        events
                                        (nthcdr at unread-command-events)))
    events))

(defun leyline--queue (events)
  "Queue EVENTS as `leyline-next' does, and return them as queued."
  (leyline--events)
  (if leyline--queued
      (leyline--ahead events)
    (setq unread-command-events (append unread-command-events events))
    events))

(defvar leyline--unread nil
  "(EVENTS . CALLBACK) for each run waiting until EVENTS were read.")

(defvar leyline--unread-timer nil)

(defun leyline--bare (event)
  "EVENT without the (t . E) or (no-record . E) around it."
  (if (memq (car-safe event) '(t no-record)) (cdr event) event))

(defun leyline--unread-p (event)
  "Whether EVENT, as queued, is still unread, though a command such as
`sit-for' read it and put it back."
  (let ((bare (leyline--bare event)))
    (seq-some (lambda (u) (eq (leyline--bare u) bare)) unread-command-events)))

(defun leyline--check-unread ()
  "Call back each run whose events were read."
  (dolist (entry leyline--unread)
    (unless (seq-some #'leyline--unread-p (car entry))
      (setq leyline--unread (delq entry leyline--unread))
      (with-demoted-errors "leyline: %S" (funcall (cdr entry) nil))))
  (unless leyline--unread
    (remove-hook 'post-command-hook #'leyline--check-unread)
    (when leyline--unread-timer
      (cancel-timer leyline--unread-timer)
      (setq leyline--unread-timer nil))))

(defun leyline--when-read (events callback)
  "Call CALLBACK with nil once the command loop has read EVENTS: after the
command that read them, or once idle, as within a prefix key."
  (push (cons events callback) leyline--unread)
  (add-hook 'post-command-hook #'leyline--check-unread)
  (unless leyline--unread-timer
    (setq leyline--unread-timer (run-with-idle-timer 0 t #'leyline--check-unread))))

;;;###autoload
(defun leyline-next (&rest events)
  "Have the command loop read EVENTS after the ones queued before them.
In `leyline-run' they go ahead of the events that waited when it
started and stay out of keyboard macros, which record the command
itself, and the run is done once they were read."
  (let ((queued (leyline--queue events)))
    (when leyline--pending
      (leyline--when-read queued (leyline--done nil)))))

;;;; Calls

(defun leyline--done (done)
  "DONE, and the running `leyline-run''s own callback for one call, as one."
  (let ((own (and leyline--pending (funcall leyline--pending))))
    (if (and done own)
        (lambda (err) (unwind-protect (funcall done err) (funcall own err)))
      (or done own))))

;;;###autoload
(defun leyline-call (fn &optional done)
  "Call FN from the command loop, as a command, so that it may prompt and
\[keyboard-quit] quits it, then DONE, if any, with the error it signaled
or nil.  FN sees the command before as `last-command', and what it
changes is one step, which `leyline-undo' undoes.  When something else
reads the call's event, such as a prefix key or `read-char', FN never
runs and DONE gets an error."
  (let* ((previous last-command)
         (done (leyline--done done))
         (pending leyline--pending)
         (ran nil)
         (queued
          (leyline--queue
           (list
            (leyline-event
             'leyline-call
             (lambda ()
               (setq ran t last-command previous)
         (let ((failed nil) result)
           ;; What FN queues goes ahead too, and its run waits for it.
           (condition-case err
               (setq result (let ((leyline--queued t)
                                  (leyline--waiting (copy-sequence unread-command-events))
                                  (leyline--pending pending))
                              (leyline--record-changes fn)))
             ((debug t) (setq failed err)))
           (when done (funcall done failed))
           (if failed (signal (car failed) (cdr failed)) result))))))))
    (when done
      (leyline--when-read queued (lambda (_)
                                   (unless ran
                                     (funcall done '(error "leyline: the call's event was read by another command"))))))))

;;;###autoload
(defun leyline-prompt (command &optional done)
  "Open \[execute-extended-command] with COMMAND filled in, from the
command loop, then call DONE, if any, once COMMAND ran, with the error
if the prompt was quit or COMMAND signaled."
  (leyline-call (lambda ()
                  (let ((name (symbol-name command)))
                    (minibuffer-with-setup-hook (lambda () (insert name))
                      (call-interactively #'execute-extended-command))))
                done))

;;;###autoload
(defun leyline-call-with-text (command text &optional done)
  "Call COMMAND from the command loop with TEXT typed at its first
prompt, which exits when the prompt takes any text or TEXT completes
exactly; then DONE, as for `leyline-call'.  It exits with the key RET
is bound to."
  (leyline-call
   (lambda ()
     (minibuffer-with-setup-hook
         (lambda ()
           (delete-minibuffer-contents)
           (insert text)
           (when (or (not minibuffer-completion-table)
                     (not minibuffer-completion-confirm)
                     (test-completion text minibuffer-completion-table minibuffer-completion-predicate))
             (push '(no-record . ?\r) unread-command-events)))
       (let ((command (or (command-remapping command) command)))
         (setq this-command command real-this-command command)
         (call-interactively command))))
   done))

(defun leyline--call (event)
  "Call the function of EVENT, a `leyline-call' event."
  (interactive "e")
  (funcall (caar (nth 3 event))))

(defvar-keymap leyline--events-map
  "<leyline-call>" #'leyline--call)

(defvar leyline-command-functions nil
  "Functions called with (COMMANDS ON), COMMANDS being the ones leyline uses.
ON is t when leyline starts using them and nil when it stops.  Use it so
a package such as multiple-cursors runs them once, not at each cursor.
Add functions before the first voice command runs.")

(define-minor-mode leyline--events-mode
  "Run the events leyline queues."
  :global t :group 'leyline :keymap leyline--events-map
  (let ((commands (leyline-commands)))
    (run-hook-wrapped 'leyline-command-functions
                      (lambda (fn) (with-demoted-errors "leyline: %S" (funcall fn commands leyline--events-mode)) nil))))

;;;###autoload
(defun leyline-commands ()
  "The commands that run leyline's events."
  (list 'leyline--call))

(defun leyline--events ()
  (unless leyline--events-mode (leyline--events-mode 1)))

;;;; Running a command

;;;###autoload
(defun leyline-run (fn done)
  "Call FN as one undo step in every buffer it changes, which
`leyline-undo' undoes, with what it queues ahead of what waits; then
call DONE with nil, or the error, once FN returned and every call,
prompt and key it queued has run: what a voice front end runs each command
through.  When FN signals, DONE gets the error and it is signaled too;
what FN queued before that still runs."
  (let* ((pending 1)
         (failed nil)
         (finish (lambda (err)
                   (when (and err (not failed)) (setq failed err))
                   (when (zerop (cl-decf pending)) (funcall done failed)))))
    (condition-case err
        (let ((leyline--queued t)
              (leyline--waiting (copy-sequence unread-command-events))
              (leyline--pending (lambda () (cl-incf pending) finish)))
          (leyline--record-changes fn))
      ((debug t) (funcall finish err)
       (signal (car err) (cdr err))))
    (funcall finish nil)))

;;;; Undo

(declare-function multiple-cursors-mode "multiple-cursors-core")

(defvar leyline--history nil
  "Commands that can be undone, newest first, in every buffer.
Each entry is (WINDOW . CHANGES): the window selected before the
command, and for each buffer it touched (BUFFER UNDO-ENTRIES BEFORE
AFTER POINT MARK MARK-ACTIVE BUFFER-WINDOW), BEFORE and AFTER the
buffer's `buffer-chars-modified-tick' around it.")

(defvar leyline--redo nil
  "Commands `leyline-undo' undid, newest first, as in
`leyline--history', for `leyline-redo'.  A new one clears it.")

(defconst leyline--history-length 100)

(defvar leyline--recording nil
  "The `recursion-depth' at which `leyline--record-changes' makes what it
calls one step, so the edits in it are not steps of their own; edits in
a prompt it opens still are.")

(defvar leyline--replayed nil
  "Whether the step being recorded ran an undo or redo, which is not a
step of its own.")

(defvar leyline--remembered nil
  "While a step is recorded, the steps its prompts remembered, which it
takes in when it ends.")

(defmacro leyline--whole (&rest body)
  "Run BODY with no undo limit, so garbage collection keeps a large
edit's undo whole, as `atomic-change-group' does."
  `(let ((undo-outer-limit nil)
         (undo-limit most-positive-fixnum)
         (undo-strong-limit most-positive-fixnum))
     ,@body))

;;;###autoload
(defun leyline-undoable (buffers fn)
  "Call FN as one undo step in each of BUFFERS, which `leyline-undo'
undoes.  With BUFFERS nil, FN may prompt or visit files, and what it
changes in any buffer is the step."
  (if buffers (leyline--undoable buffers fn) (leyline--record-changes fn)))

(defun leyline--undoable (buffers fn)
  "Call FN as one undo step in each of BUFFERS, and remember it."
  (when-let* ((off (seq-find (lambda (b) (eq (buffer-local-value 'buffer-undo-list b) t)) buffers)))
    (user-error "undo is disabled in %s" (buffer-name off)))
  (let* ((window (selected-window))
         (states (mapcar #'leyline--cursor-state buffers))
         (ticks (mapcar #'buffer-chars-modified-tick buffers))
         (group (mapcan (lambda (b) (with-current-buffer b (undo-boundary) (prepare-change-group)))
                        buffers))
         (heads (mapcar (lambda (b) (buffer-local-value 'buffer-undo-list b)) buffers))
         (ok nil))
    (leyline--whole
     (unwind-protect
         (progn
           (activate-change-group group)
           (funcall fn)
           (setq ok t))
       (if ok (accept-change-group group) (cancel-change-group group)))
     (undo-amalgamate-change-group group)
     (unless (eql leyline--recording (recursion-depth))
       (leyline--remember-inner (leyline--remember window (cl-mapcar #'list buffers heads ticks states)))))))

(defun leyline--remember-inner (steps)
  "Leave STEPS, remembered in a prompt, to the step around it, if any."
  (when leyline--recording
    (setq leyline--remembered (append steps leyline--remembered))))

(defun leyline--remember (window changed)
  "Remember a step with WINDOW selected that changed buffers, CHANGED
being (BUFFER HEAD TICK STATE) for each: its undo list, tick and cursor
before it.  Return it in a list, or nil when it undoes nothing."
  (when-let* ((changes (delq nil (mapcar
                                   (pcase-lambda (`(,buffer ,head ,tick ,state))
                                     (with-current-buffer buffer
                                       (let ((entries (leyline--entries-since head)))
                                         (undo-boundary)
                                         (when entries
                                           (append (list buffer entries tick (buffer-chars-modified-tick)) state)))))
                                   changed))))
    (push (cons window changes) leyline--history)
    (setq leyline--redo nil)
    (leyline--trim 'leyline--history)
    (list (car leyline--history))))

(defun leyline--edited-p (buffer)
  "Whether BUFFER holds text a step edits: not a minibuffer,
an internal buffer or a process's buffer, and with undo on."
  (not (or (minibufferp buffer)
           (string-prefix-p " " (buffer-name buffer))
           (get-buffer-process buffer)
           (eq (buffer-local-value 'buffer-undo-list buffer) t))))

(defun leyline--record-changes (fn)
  "Call FN, which may prompt or visit files, and remember what it changed
as one step, unless it is already part of one."
  (if (eql leyline--recording (recursion-depth))
      (funcall fn)
    (leyline--record-new fn)))

(defun leyline--record-new (fn)
  "Call FN and remember what it changed as one step, which takes in the
steps its prompts remembered."
  (let ((window (selected-window))
        (existing (buffer-list))
        (mine nil))
    (let ((before (mapcan (lambda (b)
                            (when (leyline--edited-p b)
                              (with-current-buffer b
                                (undo-boundary)
                                (list (list b buffer-undo-list (buffer-chars-modified-tick)
                                            (leyline--cursor-state b))))))
                          existing))
          (leyline--replayed nil)
          (leyline--remembered nil)
          changed)
      (leyline--whole
       (unwind-protect (let ((leyline--recording (recursion-depth))) (funcall fn))
         (dolist (buffer (buffer-list))
           (when (leyline--edited-p buffer)
             (pcase (assq buffer before)
               (`(,_ ,head ,tick ,state)
                (when (/= tick (buffer-chars-modified-tick buffer))
                  (push (list buffer head tick state) changed)))
               ('nil
                (unless (memq buffer existing)
                  (push (list buffer nil nil (leyline--cursor-state buffer)) changed))))))
         (setq mine leyline--remembered)
         (when-let* (((and changed (not leyline--replayed)))
                     (step (leyline--remember window (nreverse changed))))
           (setq leyline--history (seq-remove (lambda (s) (memq s mine)) leyline--history)
                 mine step)))))
    (leyline--remember-inner mine)))

(defun leyline--entries-since (head)
  "This buffer's undo entries added since HEAD, without boundaries."
  (cl-loop for tail on buffer-undo-list
           until (eq tail head)
           when (car tail) collect (car tail)))

(defun leyline--trim (stack)
  "Keep the newest `leyline--history-length' entries of STACK, a symbol."
  (when-let* ((cut (nthcdr (1- leyline--history-length) (symbol-value stack))))
    (setcdr cut nil)))

(defun leyline--cursor-state (buffer)
  "(POINT MARK MARK-ACTIVE WINDOW) of BUFFER, POINT as its window shows it."
  (with-current-buffer buffer
    (let ((window (get-buffer-window buffer)))
      (list (if window (window-point window) (point)) (mark t) mark-active window))))

(defun leyline--replay (from to verb)
  "Undo the newest command on the stack FROM, in every buffer it changed,
and push what undoes that onto the stack TO.  VERB names it in messages."
  (let* ((changes (cdr (car (symbol-value from))))
         (edited (seq-filter (lambda (c) (nth 1 c)) changes)))
    (cond
     ((null (symbol-value from)) (user-error "nothing to %s" verb))
     ((seq-some (lambda (c) (not (buffer-live-p (car c)))) edited)
      (set from (cdr (symbol-value from)))
      (user-error "a buffer the last step changed was killed"))
     ((seq-some (lambda (c) (/= (nth 3 c) (buffer-chars-modified-tick (car c)))) edited)
      (user-error "buffer was edited since the last step")))
    (let ((window (car (car (symbol-value from))))
          (selected (selected-window))
          inverse)
      (set from (cdr (symbol-value from)))
      (when (eql leyline--recording (recursion-depth)) (setq leyline--replayed t))
      ;; An undo that fails partway, as in a narrowed buffer, can still
      ;; be redone.
      (unwind-protect
          (pcase-dolist (`(,buffer ,entries ,before ,_ ,pt ,mk ,active ,buffer-window) changes)
            (when (buffer-live-p buffer)
              (with-current-buffer buffer
                (let ((state (leyline--cursor-state buffer))
                      (head buffer-undo-list)
                      (tick (buffer-chars-modified-tick)))
                  (leyline--whole
                   (unwind-protect
                       (progn (leyline--restore entries pt mk active)
                              (leyline--carry-tick buffer before (symbol-value from)))
                     (push (append (list buffer (leyline--entries-since head) tick (buffer-chars-modified-tick)) state)
                           inverse))))
                (when (and (window-live-p buffer-window) (eq (window-buffer buffer-window) buffer))
                  (set-window-point buffer-window pt)))))
        (set to (cons (cons selected (nreverse inverse)) (symbol-value to))))
      (when (and (window-live-p window)
                 (or (not (window-minibuffer-p window)) (minibuffer-window-active-p window)))
        (select-window window))
      (setq deactivate-mark nil))))

;;;###autoload
(defun leyline-undo ()
  "Undo the last step in every buffer it changed, and put point back.
Refuse when one of them was edited since."
  (interactive)
  (leyline--replay 'leyline--history 'leyline--redo "undo"))

;;;###autoload
(defun leyline-redo ()
  "Redo what `leyline-undo' undid, until another step runs."
  (interactive)
  (leyline--replay 'leyline--redo 'leyline--history "redo"))

(defun leyline--carry-tick (buffer before stack)
  "BUFFER is now as it was at BEFORE: when STACK's next step in it left
it at BEFORE, it is as that step left it, so that step may be replayed."
  (when-let* ((change (seq-some (lambda (step) (assq buffer (cdr step))) stack)))
    (when (eql (nth 3 change) before)
      (setf (nth 3 change) (buffer-chars-modified-tick buffer)))))

(defun leyline--restore (entries pt mk active)
  "Undo ENTRIES in this buffer and put point and mark back."
  (undo-boundary)
  (when entries
    (let ((undo-in-progress t))
      (primitive-undo 1 (copy-sequence entries))))
  (undo-boundary)
  (when (bound-and-true-p multiple-cursors-mode) (multiple-cursors-mode 0))
  (deactivate-mark)
  (set-marker (mark-marker) mk)
  (goto-char pt)
  (when active (activate-mark)))


(provide 'leyline)
;;; leyline.el ends here
