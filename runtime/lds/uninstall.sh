#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Quarantine a verified installation. Never remove a profile or source checkout.
set -eu
cd "$(dirname "$0")/../.."
test -f runtime/launch/release/REVISION && test ! -e .git || exit 2
shasum -a 256 -c runtime/launch/release/SHA256SUMS >/dev/null
src=$(pwd -P)
cd ..
dest=$(mktemp -d "$PWD/.LispM-removed.XXXXXX")
mv "$src" "$dest/installation"
printf 'Archived at %s/installation\n' "$dest"
