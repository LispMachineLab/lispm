# SPDX-License-Identifier: AGPL-3.0-or-later
EMACS ?= emacs
LISPM_SDK ?= ../../sdk
LOAD_PATH = -L . -L $(LISPM_SDK)

.PHONY: test compile check

test:
	$(EMACS) -Q --batch $(LOAD_PATH) -l test/lispm-finder-test.el -f ert-run-tests-batch-and-exit

compile:
	$(EMACS) -Q --batch $(LOAD_PATH) --eval '(setq byte-compile-error-on-warn t)' \
	  -f batch-byte-compile lispm-finder.el lispm-finder-choose.el lispm-finder-i18n.el lispm-finder-render.el; \
	status=$$?; rm -f *.elc; exit $$status

check: compile test
