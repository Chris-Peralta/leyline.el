#!/usr/bin/env bash
# Runs leyline's ERT suite: it needs nothing but Emacs.
set -euo pipefail
cd "$(dirname "$0")/.."
"${EMACS:-emacs}" -Q -batch --eval '(setq load-prefer-newer t)' -L . -L test -l test/leyline-test.el -f ert-run-tests-batch-and-exit
