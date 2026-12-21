# Validation record · 15 December 2026

The working tree started from upstream 0c11a3a5ce3f2e6dd565304c4606b0e41c8c5614. Separate exported directories, disposable HOME values, the same Emacs 31.1 and the same installed arm64 SBCL kernel were used for baseline and modified tests. The logs under rmr-results include filtered test outcomes, named failures, startup errors, tree identities and raw measurements. The outcome files omit backtraces, interactive output and repeated package setup details. The summary comparison counts ERT names once across reruns. Python unittest counts are separate.

## New checks

All 14 tests passed in both source-loaded and byte-compiled runs (managed.log and byte.log). Coverage includes real sidecar deadlines without busy dispatch, rearming, disabled deadlines, waiter ordering after simulated send failure, inputs mutated after submission, priority and aging, an owner-isolated dependency graph, failed prerequisite propagation, active and queued cancellation, expired queued work, concurrency and budget limits, saturation, bounded history, invalid inputs, compiler exit failures, callback exceptions, checkpoint restoration, a real search → build → execution chain in a temporary project containing a space, an independent health probe, disconnect, recovery and crash-loop cutoff. The tests terminate only their own disposable processes.

## Reproduction details

1. From runtime/kernel run make compile and the commands in RMR.md. The SBCL compiler was absent, so make test-lisp failed before running ASDF tests. We used the installed program via LISPM_KERNEL_PROGRAM for upstream ERT, loading test/lispm-kernel-{test,program-test,package-test,exec-test,agent-test,desktop-test}.el with emacs -Q --batch -L lisp and ert-run-tests-batch-and-exit. Supply the SDK, agent/lisp, runtime/auth, desktop/lisp, Stickies, browser/lisp and locally provisioned ELPA packages on EMACSLOADPATH. Keep the trailing default load path. The static check compiles all kernel Elisp with warnings as errors.
2. Root make -k check initially failed because runtime/auth/build lacked a service. Repeating with `make check SERVICE="$AUTH"` and the locally installed trusted v0.2.8 darwin-arm64 executable passed all 405 tests. Auth tests used temporary stores. No credentials or binaries are included.
3. The desktop suite used `make -C desktop test LISPM_AGENT=../agent/lisp LISPM_AUTH=../runtime/auth LISPM_UI=../sdk LISPM_STICKIES=../builtin/stickies LISPM_BROWSER="$BROWSER_SRC"` with the installed browser Lisp directory. Additional targets were runtime/gl compile test with LISPM_UI=../../sdk, runtime/auth packaging-test and offline desktop native-test.
4. Agent kernel ERT used the real executable and the selector ^lispm-elisp-kernel-test- from agent/test/lispm-elisp-kernel-test.el. The agent suite reused the installed packages with `make -C agent -o deps test LISPM_UI=../sdk LISPM_AUTH=../runtime/auth LISPM_KERNEL=../runtime/kernel`. Hyperbole ERT and python3 test/lispm-mcp-client-test.py were run separately when the main target returned nonzero.
5. Review RMR-COMPATIBILITY.md for display status. The original app was not replaced, signed or installed over an existing copy. A complete interactive launch and visual approval remain release gates.

## Failures and follow-up

The kernel ERT failures all occurred while creating fixture server sockets. The desktop failures include the proxy socket, a legacy auth package upgrade and three package dependency assertions. The agent suite includes blocked local networking, mixed package environments, timeouts and other failed assertions. The five agent/kernel stage-3 fixtures failed starting a local Python SSE server. Do not assume every failure has a single cause. Six Python MCP tests need local HTTP binding. The terminal module could not build offline because Cargo had no alacritty_terminal. Hyperbole was unavailable. GL runs only the compatible subset under Emacs 31. No test was altered to suppress these results.

Next verify the exact release under an unrestricted graphical login with working fixture sockets, a clean dependency setup, SBCL source build and a populated Cargo cache. Repeat on Linux. Investigate any changed test names before release.

## Matched outcomes

|Suite|Passed|Failed|Skipped|
|---|---:|---:|---:|
|Root check with auth service|405|0|0|
|Kernel client ERT|60|7|0|
|Desktop|837|5|35|
|Agent kernel|7|5|0|
|Agent|600|48|1|
|GL|5|0|3|
|Hyperbole|0|0|1|
|All upstream ERT names|1914|65|40|
|Auth packaging Python|39|0|1|
|MCP HTTP Python|0|6|0|

Both revisions produced these counts. All 2,019 individual ERT statuses matched (comparison.json). Python outcomes are reported at suite level. The 14 new regression tests are separate. A matching failure remains a failure. No binary SBCL build, Rust terminal build or desktop visual result is counted as a pass.
