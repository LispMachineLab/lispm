# Independence engineering review
Input FinalRC 62e4ccfc1a4448033b670ae16a51c3661d243e4c, SHA-256 d7f5e78e5d44e2b958841dc58c416feaed3ea1c3b5610795f7caae3eb2aa2eef. This report supersedes older milestone status. No Stable or architectural freeze approval.

| Dimension | Decision | Evidence and boundaries |
|---|---|---|
| Process | PASS | Batch cold render with no primary. Original Elisp renderer runs in a short-lived Emacs process. Viewer and application host still use GNU Emacs. |
| Lifecycle | PASS batch | Disposable refusal, normal editor exit, crash, reopen twice and clean cooperative exit. Actual save dialogs UNVERIFIED. |
| Functional | FAIL full parity | Cold renderer generated original SVG with actual icons. Home, Editor, Applications and Control Panels hit routing, selection recovery and stale rejection passed. Full GUI parity, original desktop gestures and optional callbacks remain open. |
| State | FAIL full exclusivity | Shared settings version conflict, persistence after host crash and notifications PASS for tested preferences. External Customize and legacy writers remain possible. |
| Runtime | PASS fixtures | Elisp, Hybrid, SBCL, native via existing loader. Thai text, revision fencing, change callback, undo, save and reattach passed in one Emacs. External editor embedding and extensions UNVERIFIED. |
| Fault isolation | PASS private tests | Host recovery with fresh open, LDS restart, desktop service restart, private broker restart. Integrated filesystem recovery ENVIRONMENT-BLOCKED. |

## Actual regression
The unified validation returned nonzero. See raw/native.log. Runs overlapped incremental work. Later focused tests in raw/refresh.log, notice.log, focus.log and docs-pass.log exercised notification refresh, concurrent writes, cross-runtime logical focus and document lifecycle. Cold graphical test was attempted separately and added to validator. This is not a complete post-packaging retest.

PASS 14/14 RMR ERT, 20/20 native RMR, Finder 17/17, Stickies 16/16, original Apps panel 13/13, 5 retained peer ERT, mixed load and private service tests. 60.001s actual SIGSTOP batch/private sockets with filesystem folder create and rename, notes save, four runtimes, settings write, menu construction, worker and scene operations. The app fixtures use separate disposable batch runs. No visual or mouse hardware assertion.

ENVIRONMENT-BLOCKED AF_UNIX bind EPERM despite successful TCP probe. 17 filesystem cases plus host, application and session listeners blocked. SBCL 111 tests, 1845 checks, 0 failed and 2 bind errors. Emacs 66/67 with agent daemon socket absent. Cold GUI and suspension GUI blocked before presentation. NS Guide GUI exited -6, unresolved. UNVERIFIED live focus, menus, IME, save prompts, multi-window interaction, orphan and long-term leak freedom.

## Native validation and recovery
Use fresh profile backups. From the extracted arm64 LispM-IV folder run

    shasum -a 256 -c runtime/launch/release/SHA256SUMS
    sh install-phase4.sh "$HOME/Applications/LispM-IV-Independence"
    cd "$HOME/Applications/LispM-IV-Independence"
    LISPM_LDS=retained LISPM_EDITOR=manual sh "Start LispM.command"

Compatibility mode remains the default for plain sh "Start LispM.command". In viewer try C-c m, M-x iv-system-settings, iv-app-manager, C-c f and C-c e. M-x iv-system-shutdown requests cooperative shutdown. Resume any suspended owners and respond to save prompts. Close before returning to the previous installation. sh runtime/lds/uninstall.sh archives the verified installation. Existing profile and custom.el need a separate backup.

From source in a graphical Terminal with cached dependencies, Emacs 31.1, SBCL, Python 3.9+ and Xcode tools run

    sh runtime/lds/validate-macos.sh --gui
    LISPM_SOAK=1 LISPM_SOAK_SECONDS=86400 sh runtime/lds/validate-macos.sh --gui

Use a disposable account for manual acceptance. Verify three scenarios independently. Start manual without editor, inspect wallpaper, menus, launch apps and settings, then open editor. During a 60s pause verify actual Finder writes, Stickies persistence, app close, native move/resize/focus and pending cleanup. Resume before clean shutdown. Repeat with editor exit and crash, confirm same viewer and services, then restart editor. Graphical fixtures automate only subsets. Emacs 32 deferred.
