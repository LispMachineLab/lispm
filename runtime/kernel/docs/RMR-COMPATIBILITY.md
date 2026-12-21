# Compatibility and limitations

## Preservation checks

The base and modified Git trees for desktop, builtin, sdk and agent are identical, including file modes, early init, splash, icons, menu definitions, themes, keyboard maps, window controls, application registration and Store. See rmr-results/identity.txt. The root Makefile, original README and licensing are unchanged. A tree comparison establishes source identity. It cannot prove pixel identity, rendering order or timing.

The startup probes used fresh HOME directories and the same Emacs.app binary with --init-directory for both builds. Both GUI launches aborted with signal 6 before an observable frame. Clean batch startup timed out at 30 seconds during offline package initialization. With locally available packages and browser sources both executions reached desktop setup and failed at the existing server-start call because the environment denied socket binding. No startup code was altered to suppress the failure. A working interactive desktop, splash, loaded user apps and a before/after screenshot comparison remain unverified. No graphical output was simulated.

## Real display acceptance procedure

1. Use separate checkouts of the pinned base and this release with equal copies of an isolated test profile. Use one Emacs binary, native sidecar, display scale, appearance, fonts, locale, installed packages and monitor.
2. Start each with the original desktop command. Record first frame, installer, splash, application launcher, a menu, Finder, Stickies and the Kernel panel. Compare layout and static pixels excluding volatile values such as clock digits. Fail on unexplained differences.
3. Open a disposable file, use the normal shortcuts and app workflows, launch an agent sidebar refresh and build workload. Verify editing and window focus during output and after a disposable kernel process exits. Keep unsaved real files outside this test.
4. Run the same tests under a normal macOS login and Fedora graphical session, including the socket and HTTP fixtures that the current environment could not host.

## Compatibility boundaries

* Existing entry points, protocol number, request forms, owner generations, native worker pool, callbacks, wire encoding and fallback paths remain. A late reply may now lose to a previously imprecise timeout. The pending table and runtime are internal implementation details. Restart Emacs before using this source.
* Compiling SBCL sources needs a local compiler. The worker source, ASDF definition and build script determine the upstream download pin. These remain unchanged to retain the installed native worker. The management code is in the kernel's Emacs Lisp layer. It does not add native SBCL primitives. The registered service API is optional. The stock desktop continues to use its existing runtime lifecycle.
* The owner field is a scheduling identity, not a security boundary. All local code runs with the user's privileges. Use trusted paths, service arguments, input data, log directories and workspaces. Task costs are cooperative estimates. No per-process RSS limits, cgroups or CPU affinity are imposed. Maximum active tasks, input size estimate, concurrency, cost units and native stream credit provide backpressure. Upstream native per-owner and total caps still apply.
* A probe reports response failure. A hung but live process is not arbitrarily killed by a health timer. The default retry policy covers exits and missing startup greetings. No automatic replay, general-purpose hot swap or persistence of in-flight operations. A log write is synchronous when explicitly enabled and should use a fast dedicated private directory.
* Emacs still executes timers, dispatch, callbacks, UI updates and remaining synchronous paths on its main thread. Examples include the Buffer Manager's first ps lookup, clipboard pbpaste, some git/package probes, session row sorting and fallback Elisp scans. Blocking Lisp can delay deadlines and recovery. One alarm belongs to each active kernel, plus individual timers for waiting managed tasks. Timing is wall-clock based, not real-time.
* macOS arm64 with Emacs 31.1 was the only tested host. Native Linux, Intel Mac, Emacs 30 and 32, a full native build, and working display and network services require verification.
