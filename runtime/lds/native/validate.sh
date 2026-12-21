#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")/../../.."
test "$(uname -sm)" = "Darwin arm64"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
unset LDS_TEST
export XDG_CACHE_HOME="$(mktemp -d /tmp/lispm-cache.XXXXXX)"
trap 'rm -rf "$XDG_CACHE_HOME"' EXIT
make -C runtime/kernel all
sh runtime/lds/native/verify.sh
python3 -IB runtime/lds/native/bench.py
failed=0
python3 -IB runtime/lds/native/endurance.py 0 || failed=1
for test in ipc/test_private lds/test_frames ipc/test_lifecycle ipc/test_ipc lds/test_lds; do
  python3 -B "runtime/$test.py" || failed=1
done
make -C runtime/kernel test-lisp || failed=1
if command -v emacs >/dev/null; then
  sh runtime/lds/native/verify.sh --compare || failed=1
  python3 -IB runtime/lds/native/esl-test.py || failed=1
  (cd runtime/lds/native && python3 -IB input-test.py --check) || failed=1
  LISPM_KERNEL_PROGRAM="$PWD/runtime/kernel/build/lispm-kernel" emacs -Q --batch -L runtime/kernel/lisp -l runtime/kernel/test/lispm-kernel-rmr-test.el -f ert-run-tests-batch-and-exit || failed=1
else
  echo "Optional ESL and original Elisp comparisons skipped"
fi
echo "Graphical validation requires manual inspection. See runtime/lds/native/README.md"
python3 -IB runtime/lds/native/desktop_runtime.py || failed=1
exit "$failed"
