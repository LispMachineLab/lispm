#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")"
case ${1:-15m} in
  15m) n=900;; 1h) n=3600;; 6h) n=21600;; 24h) n=86400;;
  *) echo "choose 15m, 1h, 6h or 24h" >&2; exit 2;;
esac
exec python3 -IB exercise.py "$n"
