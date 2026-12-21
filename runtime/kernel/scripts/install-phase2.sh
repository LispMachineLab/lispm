#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Install the extracted release in a new location, preserving the upstream frontend.
set -eu
root=$(CDPATH= cd "$(dirname "$0")/../../.." && pwd -P)
dest=${1:-"$HOME/Applications/LispM-RMR-II"}
case "$dest" in /*) ;; *) echo "Specify an absolute destination" >&2; exit 2;; esac
mkdir -p "$(dirname "$dest")"
parent=$(CDPATH= cd "$(dirname "$dest")" && pwd -P)
case "$parent/" in "$root/"*) echo "Choose a directory outside the source tree" >&2; exit 2;; esac
manifest=runtime/kernel/docs/phase2/SHA256SUMS
cd "$root"
test -f "$manifest" || { echo "Run from the verified release archive" >&2; exit 1; }
shasum -a 256 -c "$manifest" >/dev/null
mkdir "$dest" || { echo "Destination must be new" >&2; exit 1; }
# Copy only release members, excluding caches and local changes.
cut -c 67- "$manifest" | while IFS= read -r name; do
  mkdir -p "$dest/$(dirname "$name")"
  cp -p "$name" "$dest/$name"
done
cp -p "$manifest" "$dest/$manifest"
cd "$dest"
shasum -a 256 -c "$manifest" >/dev/null
if [ "$(uname -s)-$(uname -m)" != Darwin-arm64 ]; then
  make -B -C runtime/kernel all
fi
printf '(quit)\n' | runtime/kernel/build/lispm-kernel | grep -q ':rmr-v2'
printf 'Installed in %s\n' "$dest"
printf 'Start with the original graphical Emacs using --init-directory "%s/desktop"\n' "$dest"
