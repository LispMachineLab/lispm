# SPDX-License-Identifier: AGPL-3.0-or-later
EMACS ?= emacs

.PHONY: all check test-sdk compile-sdk test-builtin compile-builtin test-runtime compile-runtime

all: check

compile-sdk:
	$(MAKE) -C sdk compile EMACS=$(EMACS)

test-sdk:
	$(MAKE) -C sdk test EMACS=$(EMACS)

compile-builtin:
	$(MAKE) -C builtin/finder compile EMACS=$(EMACS) LISPM_SDK=../../sdk
	$(MAKE) -C builtin/stickies compile EMACS=$(EMACS) LISPM_UI=../../sdk

test-builtin:
	$(MAKE) -C builtin/finder test EMACS=$(EMACS) LISPM_SDK=../../sdk
	$(MAKE) -C builtin/stickies test EMACS=$(EMACS) LISPM_UI=../../sdk

compile-runtime:
	$(MAKE) -C runtime/auth compile EMACS=$(EMACS) LISPM_UI=../../sdk
	$(MAKE) -C runtime/security compile EMACS=$(EMACS) LISPM_UI=../../sdk

test-runtime:
	$(MAKE) -C runtime/auth test EMACS=$(EMACS) LISPM_UI=../../sdk
	$(MAKE) -C runtime/security test EMACS=$(EMACS) LISPM_UI=../../sdk

compile-agent:
	$(MAKE) -C agent compile EMACS=$(EMACS) LISPM_UI=../sdk LISPM_AUTH=../runtime/auth

check: compile-sdk test-sdk compile-builtin test-builtin compile-runtime test-runtime
