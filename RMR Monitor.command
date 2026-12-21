#!/bin/sh
set -eu
LISPM_IV_ROOT=$(CDPATH= cd "$(dirname "$0")" && pwd -P)
export LISPM_IV_ROOT LISPM_APPLICATION_ID=org.lispm.monitor
exec "$LISPM_IV_ROOT/runtime/iv/Monitor.lapp/Contents/Monitor"
