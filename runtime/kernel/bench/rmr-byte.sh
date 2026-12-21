#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# From runtime/kernel.  Supply baseline kernel directory and executable.
set -eu
: "${1:?baseline runtime/kernel}" "${2:?kernel executable}"
export LISPM_KERNEL_PROGRAM="$2"
unset EMACSLOADPATH
tmp=$(mktemp -d)
export HOME="$tmp"
for variant in before after; do
  dir="$tmp/$variant"
  mkdir "$dir"
  src=lisp
  if [ "$variant" = before ]; then src="$1/lisp"; fi
  cp "$src/lispm-kernel.el" "$dir/"
  emacs -Q --batch -L "$dir" --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile "$dir/lispm-kernel.el"
  echo "$variant"
  emacs -Q --batch -L "$dir" -l bench/rmr-pressure.el
done
cp lisp/lispm-kernel-rmr.el "$tmp/after/"
emacs -Q --batch -L "$tmp/after" --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile "$tmp/after/lispm-kernel-rmr.el"
emacs -Q --batch -L "$tmp/after" -l test/lispm-kernel-rmr-test.el -f ert-run-tests-batch-and-exit
