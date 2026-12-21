#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Preserve the original upstream shallow boundary without rewriting commit IDs.
set -eu
dest=${1:?use sh restore.sh NEW_DIRECTORY}
base=$(cd "$(dirname "$0")" && pwd)
mkdir "$dest"
git init -q "$dest"
printf '%s\n' 0a0aa7d669f50f7d4bbfc30a5b73caeaa41d2a56 >"$dest/.git/shallow"
git -C "$dest" fetch "$base/NativeFoundation.bundle" refs/heads/work/native-foundation:refs/heads/work/native-foundation refs/tags/native-before-windows-39ce227:refs/tags/native-before-windows-39ce227
git -C "$dest" switch work/native-foundation
test "$(git -C "$dest" rev-parse HEAD)" = "$(cat "$base/REVISION")"
git -C "$dest" fsck --full
