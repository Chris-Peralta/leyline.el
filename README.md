# leyline.el

Run a command that arrives from outside the command loop like a native
command runs.

## Why use this

Voice control delivers commands from a process: Talon, phony and
incant.el all hand Emacs a command while the command loop is busy.
Say "rename foo to bar then save all".

Without leyline:

- The rename's prompt and "save all" race, so "save all" may run first
  and save the files before they change.
- The voice engine hears that the rename is done before the prompt is
  answered, and moves on.
- Emacs's `undo` reverts the rename in one buffer, leaving the other two
  renamed.

With leyline:

- "save all" waits until the prompt is answered.
- The engine hears "done" once the rename has really run.
- One "scratch that" reverts all three files and puts point back where
  it was, and refuses if you typed in one of them since.

It works with any library that runs commands outside of the command loop.

What each part gives:

| Function | What it gives |
|---|---|
| `leyline-run` | Runs a command as one undo step in every buffer it changed, and calls back once any queued prompt or call has run. A voice front end can run each command through it. |
| `leyline-call` | Queues a function to run from the command loop, as a command, so it can prompt and be quit by `C-g`. |
| `leyline-prompt` | Opens `M-x` with a command filled in, from the command loop; calls back once the command ran or the prompt was quit. |
| `leyline-call-with-text` | Calls a command with text typed in its first prompt. |
| `leyline-next` | Adds events to the queue. In `leyline-run` they go ahead of input that was waiting. |
| `leyline-undoable` | Makes a function's edits one undo step over the buffers it touches. |
| `leyline-undo`, `leyline-redo` | Undo and redo leyline commands in every buffer. |
| `leyline-command-functions` | Tells a package such as multiple-cursors which commands leyline uses, so it runs them once instead of at each cursor. |

## Install

```elisp
(use-package leyline :vc (:url "https://github.com/Chris-Peralta/leyline.el" :rev :newest))
```

leyline requires Emacs 30.1.

## Use it with incant.el

```elisp
;; Each voice command is one undo step in every buffer it changed, and
;; ensures Incant gets a response as described above
(setopt incant-run-function #'leyline-run)
```

## Use it with phony.el

For [phony](https://github.com/ErikPrantare/phony.el), use it like this:

```elisp
;; undo an entire voice command
(phony-defun my-scratch-that ("scratch that") :interactive t
  (leyline-undo))

;; Redo an entire voice command
(phony-defun my-redo-that ("redo that") :interactive t
  (leyline-redo))

;; "switch to notes" switches to the buffer "notes" through the prompt,
;; so completion picks the buffer as if you typed.
(phony-defun my-switch ("switch to" (name phony--builtin-phrase)) :interactive t
  (leyline-call-with-text #'switch-to-buffer name))

;; "replace foo" asks what to replace foo with.  In "replace foo then
;; save all", the save waits until you answer.
(phony-defun my-replace ("replace" (from phony--builtin-phrase)) :interactive t
  (leyline-call-with-text #'query-replace from))

;; "run sort lines" opens M-x with sort-lines filled in, for you to
;; confirm with RET or quit.
(phony-defun my-run ("run" (name phony--builtin-phrase)) :interactive t
  (leyline-prompt (intern (string-replace " " "-" name))))
```

Tome's README has Tome's lines.

## License

AGPL-3.0-or-later.
