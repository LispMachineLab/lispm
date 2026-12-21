#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p Monitor.lapp/Contents
swiftc -O -module-cache-path "${TMPDIR:-/tmp}/lispm-iv-modules-$(id -u)" Channel.swift main.swift -o Monitor.lapp/Contents/Monitor
