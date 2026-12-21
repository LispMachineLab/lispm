#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")/../.."
dest=${1:?pass a new results directory}
mkdir "$dest"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git archive pre-native-input:runtime/kernel/lisp | tar -xf - -C "$tmp"
export LISPM_KERNEL_PROGRAM="$PWD/runtime/kernel/build/lispm-kernel"
for i in 1 2 3 4 5 6; do
    order="base updated"
    if [ $((i % 2)) = 0 ]; then order="updated base"; fi
    for version in $order; do
        path=runtime/kernel/lisp
        if [ "$version" = base ]; then path="$tmp"; fi
        LISPM_RMR_RUNS=1 emacs -Q --batch -L "$path" -l runtime/kernel/bench/rmr-compare.el >>"$dest/pair-$version.jsonl"
    done
done
