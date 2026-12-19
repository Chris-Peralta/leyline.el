#!/usr/bin/env bash
# leyline's checks: its ERT suite, then a byte compilation with no
# warnings.
set -euo pipefail
cd "$(dirname "$0")/.."
tools/ert.sh 2>&1 | grep -Ev '^   passed'
"${EMACS:-emacs}" -Q -batch -L . --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile leyline.el
rm -f leyline.elc
