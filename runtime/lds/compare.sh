#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")/../.."
out=${1:?supply a new directory}
mkdir "$out"
out=$(cd "$out" && pwd)
trial=$(mktemp -d /tmp/rmr.XXXXXX)
trap 'rm -rf "$trial"' EXIT
export HOME="$trial" TMPDIR="$trial"
unset LISPM_IV_POOL LISPM_IV_ROLE LISPM_RMR_SOCKET LISPM_RMR_AUDIT
for name in upstream baseline original rc; do
    case "$name" in
        upstream) revision=0c11a3a ;;
        original) revision=iv-closure-base ;;
        baseline) revision=iv-independence-base ;;
        rc) revision=HEAD ;;
    esac
    mkdir "$trial/$name"
    if [ "$name" = rc ]; then
        cp -R runtime/kernel/. "$trial/$name/"
    else
        git archive "$revision:runtime/kernel" | tar -xf - -C "$trial/$name"
    fi
    make -C "$trial/$name" all
done
mkdir "$trial/slots"
for n in 0 1 2 3 4 5 6 7; do touch "$trial/slots/$n"; done
for n in 1 2 3 4 5; do
    names="upstream baseline original rc governed"
    if [ $((n % 2)) = 0 ]; then names="governed rc original baseline upstream"; fi
    for name in $names; do
        path=$trial/$name
        unset LISPM_IV_POOL
        if [ "$name" = governed ]; then
            export LISPM_IV_POOL="$trial/slots"
            path=$trial/rc
        fi
        LISPM_RMR_RUNS=1 LISPM_KERNEL_PROGRAM="$path/build/lispm-kernel" emacs -Q --batch -L "$path/lisp" -l runtime/kernel/bench/rmr-compare.el >>"$out/$name.jsonl"
    done
done
