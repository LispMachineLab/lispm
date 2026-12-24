#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Thin installer wrapper delegating to LispMachineLab/lispm-desktop's install.sh.
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
SIBLING="$SCRIPT_DIR/../lispm-desktop/install.sh"

if [ -r "$SIBLING" ]; then
  exec sh "$SIBLING" "$@"
fi

INSTALLER_URL="${LISPM_INSTALLER_URL:-https://raw.githubusercontent.com/LispMachineLab/lispm-desktop/main/install.sh}"
TMP="$(mktemp "${TMPDIR:-/tmp}/lispm-install.XXXXXX")"
trap 'rm -f "$TMP"' EXIT
curl -fsSL "$INSTALLER_URL" -o "$TMP"
exec sh "$TMP" "$@"
