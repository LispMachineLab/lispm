# SPDX-License-Identifier: AGPL-3.0-or-later
EMACS ?= emacs

.PHONY: all compile test clean

all: compile test

compile:
	$(EMACS) -Q --batch -L lisp --eval '(setq byte-compile-error-on-warn t)' \
	  -f batch-byte-compile lisp/lispm.el desktop/early-init.el desktop/init.el \
	  desktop/lisp/lispm-desktop-early.el desktop/lisp/lispm-desktop.el
	rm -f lisp/*.elc desktop/*.elc desktop/lisp/*.elc

test:
	$(EMACS) -Q --batch -L lisp -L test \
	  -l test/lispm-umbrella-test.el \
	  -l test/lispm-transition-shim-test.el \
	  -f ert-run-tests-batch-and-exit

clean:
	rm -f lisp/*.elc desktop/*.elc desktop/lisp/*.elc test/*.elc
