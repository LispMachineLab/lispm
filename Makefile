# SPDX-License-Identifier: AGPL-3.0-or-later
EMACS ?= emacs
ECOSYSTEM_ROOT ?= $(abspath ..)
BASELINE ?=
STRICT ?=

.PHONY: all compile test check-ecosystem-boundaries clean

all: compile test

compile:
	$(EMACS) -Q --batch -L lisp -L scripts --eval '(setq byte-compile-error-on-warn t)' \
	  -f batch-byte-compile lisp/lispm.el desktop/early-init.el desktop/init.el \
	  desktop/lisp/lispm-desktop-early.el desktop/lisp/lispm-desktop.el \
	  scripts/check-ecosystem-boundaries.el
	rm -f lisp/*.elc desktop/*.elc desktop/lisp/*.elc scripts/*.elc

test:
	$(EMACS) -Q --batch -L lisp -L scripts -L test \
	  -l test/lispm-umbrella-test.el \
	  -l test/lispm-transition-shim-test.el \
	  -l test/lispm-ecosystem-boundaries-test.el \
	  -f ert-run-tests-batch-and-exit

check-ecosystem-boundaries:
	$(EMACS) -Q --batch -L scripts \
	  -l scripts/check-ecosystem-boundaries.el \
	  -f lispm-ecosystem-boundaries-batch-and-exit -- \
	  --root "$(ECOSYSTEM_ROOT)" \
	  $(if $(BASELINE),--baseline "$(BASELINE)") \
	  $(if $(STRICT),--strict)

clean:
	rm -f lisp/*.elc desktop/*.elc desktop/lisp/*.elc scripts/*.elc test/*.elc
