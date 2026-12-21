#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")/../.."
dest=${1:?supply a new output directory}
sh runtime/iv/paired.sh "$dest"
out=$(cd "$dest" && pwd)
root=$PWD
trial=$(mktemp -d)
trap 'rm -rf "$trial"' EXIT
export HOME="$trial" LISPM_APP_HOME="$trial/apps"
for rev in 0c11a3a f208142 52f90aa ed4d45c 78444e3; do
    mkdir "$trial/$rev"
    git archive "$rev:runtime/kernel" | tar -xf - -C "$trial/$rev"
    (cd "$trial/$rev"
     make all
     LISPM_KERNEL_PROGRAM="$PWD/build/lispm-kernel" LISPM_RMR_RUNS=5 emacs -Q --batch -L lisp \
        -l "$root/runtime/kernel/bench/rmr-compare.el" >"$out/$rev.jsonl")
done
export LISPM_KERNEL_PROGRAM="$root/runtime/kernel/build/lispm-kernel"
LISPM_RMR_RUNS=5 emacs -Q --batch -L runtime/kernel/lisp -l runtime/kernel/bench/rmr-compare.el >"$out/last.jsonl"
for i in 1 2 3; do
    emacs -Q --batch -L "$trial/78444e3/lisp" -l runtime/iv/mixed.el >>"$out/end-before.jsonl"
    emacs -Q --batch -L runtime/kernel/lisp -l runtime/iv/mixed.el >>"$out/end-tuned.jsonl"
done
python3 -B runtime/iv/report.py "$out" >"$out/REPORT.md"
