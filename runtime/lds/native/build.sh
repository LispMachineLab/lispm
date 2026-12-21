#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build
clang -arch arm64 -fobjc-arc -Wall -Werror -framework Cocoa bridge.m -o build/bridge
clang -arch arm64 -Wall -Werror -fobjc-arc -framework Cocoa input-test.m -o build/input-test
clang -arch arm64 -Wall -Werror -fobjc-arc -framework Foundation framing-test.m -o build/framing-test
sbcl --noinform --no-sysinit --no-userinit --non-interactive --eval '(compile-file "appkit.lisp" :output-file "build/appkit.fasl")' --eval '(compile-file "desktop.lisp" :output-file "build/desktop.fasl")'
python3 -IB assets.py
