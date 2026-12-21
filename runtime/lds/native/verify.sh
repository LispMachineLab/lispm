#!/bin/sh
set -eu
cd "$(dirname "$0")"
trial=$(mktemp -d /tmp/lds.XXXXXX)
trap 'rm -rf "$trial"' EXIT
mkdir "$trial/bin" "$trial/home"
for exe in sbcl python3 clang make dirname mkdir sh; do
  ln -s "$(command -v "$exe")" "$trial/bin/$exe"
done
(
  export HOME="$trial/home" PATH="$trial/bin"
  unset EMACS EMACSLOADPATH LISPM_EMACS LISPM_IV_POOL LISPM_KERNEL_PROGRAM LISPM_APP_HOME
  if command -v emacs; then exit 1; fi
  if [ -f ../../kernel/Makefile ]; then make -C ../../kernel all; fi
  sh build.sh
  python3 -IB test_transport.py
  sbcl --noinform --no-userinit --no-sysinit --script geometry-test.lisp >"$trial/output"
  python3 -IB slice.py --test
  python3 -IB slice.py --desktop --test
  LDS_TEST=1 python3 -IB slice.py --desktop
  LDS_TEST=1 python3 -IB slice.py
)
if [ "${1:-}" = --compare ]; then
  emacs -Q --batch -l reference.el >"$trial/reference"
  cmp "$trial/reference" "$trial/output"
  echo "PASS 900 geometry, 630 grid and 576 snap cases against Elisp"
fi
