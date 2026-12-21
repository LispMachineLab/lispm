# LispM kernel RMR preview 1

This change is confined to runtime/kernel. The original app, startup code and desktop still own the user experience. There is no second launcher, application format, GUI process or required package. [API](RMR-API.md) · [Architecture](RMR-ARCHITECTURE.md) · [Compatibility](RMR-COMPATIBILITY.md) · [Measurements](RMR-BENCHMARKS.md) · [Validation](RMR-VALIDATION.md).

## What is active

Existing users of lispm-kernel.el get a one-shot request deadline alarm and a fix for failed control sends. Loading the existing desktop does not start extra kernels. Applications can explicitly require lispm-kernel-rmr for managed task graphs and service supervision. Existing requests retain the upstream wire format and bypass the optional graph. Each managed service runs a separate copy of the original kernel on demand.

## Build and test

Use a fresh checkout or unpack into a new directory. From the root of this tree, with GNU Make, an SVG-enabled Emacs (30.1+ upstream, 31.1 tested), a C compiler for the integration test and SBCL for source builds:

```sh
make -C runtime/kernel compile
make -C runtime/kernel all test-lisp
make -C runtime/kernel test-rmr
make -C runtime/kernel bench-rmr
make -C runtime/kernel test-emacs LISPM_UI=../../sdk LISPM_AGENT=../../agent/lisp LISPM_AUTH=../auth
```

The original test-emacs target needs dependencies for the agent tests. Upstream make check also expects a separately built auth service. See the upstream README and runtime/auth/Makefile.

Use a previously installed **trusted** program instead of rebuilding on a Mac with the standard layout:

```sh
K="$HOME/.lispm/sys/lispm/runtime/kernel/prebuilt/9ad96344b1f366b5/lispm-kernel-aarch64-apple-darwin"
test -x "$K" && make -C runtime/kernel test-rmr RMR_PROGRAM="$K"
make -C runtime/kernel bench-rmr RMR_PROGRAM="$K"
```

The package does not redistribute any binary or copy user configuration. The upstream prebuilt pin applies to the compressed download. For Linux with no matching prebuilt, build locally. Set lispm-kernel-program-source to 'build in the normal LispM configuration if using that upstream option. On Fedora use the normal system-provided Emacs, SBCL, git, curl, make and C toolchain. Fedora and Debian variants still need native verification.

## Install without replacing an existing application

For a fresh installation unpack this source into a separate writable location. Follow desktop/README.org for the original platform installer and its prerequisites. For a source launch, use the same upstream Emacs startup from the root of this tree:

```sh
emacs --init-directory "$PWD/desktop"
```

On macOS with a terminal-only PATH Emacs, use the graphical executable:

```sh
/Applications/Emacs.app/Contents/MacOS/Emacs --init-directory "$PWD/desktop"
```

First launch may install original dependencies or need network access. Never point this preview at a live profile for a test. For an isolated trial, set HOME to a fresh private directory before the launch. To verify which module was loaded, evaluate `(locate-library "lispm-kernel")` after the existing Kernel panel has enabled it. A checkout next to an already installed application does not automatically change that installation.

For a maintained Git checkout matching upstream, the release includes the reviewable series under runtime/kernel/docs/rmr-results. Apply it only on a separate branch starting from the pinned commit, using `git am /absolute/path/to/kernel-rmr.mbox`. Use a clean checkout for rollback. Existing applications require no migration. Close all preview sessions before switching back. Do not hot-load new structures into a running old session or copy stale .elc files.

## Scope and release contents

The source is based on 0c11a3a5ce3f2e6dd565304c4606b0e41c8c5614. All original notices remain. New Elisp, tests and measurement tools use AGPL-3.0-or-later. SHA256SUMS covers every other exported file. Check from the extracted repository root with `shasum -a 256 -c runtime/kernel/docs/rmr-results/SHA256SUMS`. Compare source before generating local build artifacts.
