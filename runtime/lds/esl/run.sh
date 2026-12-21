#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
deps=${LISPM_DEPS:-"$HOME/.lispm/user/elpa"}
browser=${BROWSER_SRC:-"$HOME/.lispm/sys/lispm-browser/lisp"}
trial=$(mktemp -d /tmp/esl.XXXXXX)
trap 'rm -rf "$trial"' EXIT
export HOME="$trial" LISPM_APP_HOME="$trial/profile" LISPM_IV_ROOT="$PWD" LISPM_IV_ROLE=applications
unset LISPM_LDS_ENDPOINT LISPM_RMR_SOCKET
export EMACSLOADPATH="$PWD/runtime/kernel/lisp:$PWD/sdk:$PWD/runtime/auth:$PWD/agent/lisp:$PWD/desktop/lisp:$PWD/builtin/finder:$PWD/builtin/stickies:$browser:$(find "$deps" -maxdepth 1 -type d |paste -sd : -):"
python3 -IB runtime/launch/lapp.py install runtime/lds/esl/TextEdit.lapp
emacs -Q --batch -l runtime/lds/app-host.el -l runtime/lds/esl/integration.el
emacs -Q --batch -l runtime/lds/esl/test.el -f ert-run-tests-batch-and-exit
