# Application review evidence

Darwin arm64, SBCL 2.6.11 and GNU Emacs 31.1, 16 December 2026. Source baseline iv-app-base. Review build only. No Emacs 32 run requested.

## Acceptance matrix

| Result | Check | Observation |
|---|---|---|
| PASS | Build and focused RMR | Kernel and Monitor built. ERT 14/14, extended 20/20 including the original tests, scheduler 6/6 and 33 checks. Admission and held-credit timeout/cancel passed |
| PASS | Original application tests | Finder 17/17, Stickies 16/16, App Manager 13/13. The old Finder host-reference violation was fixed via a directory handler hook |
| PASS | Installed runtimes | Disposable profile, real bundles, automated affirmative trust response in the test only. Notes attached and closed, Counter returned real matches, Clock wrote a timestamp, Monitor --probe completed 100 echoes. Registry empty at end |
| PASS | Launch and private IPC | Launch suite 6/6, private 13/13, router 4/4, session 1/1, integration 3/3, desktop smoke 2/2. Private broker restart passed |
| PASS | Shared host fault | Kill Emacs, run the launcher's bounded restart helper, check empty inventory before explicit open, restore saved note, reject fourth retry. 1732.33 ms including adapter startup and explicit reopen. The test adapter creates its own private broker. Continuous production broker survival requires the filesystem test |
| PASS | Batch suspension | Primary stopped by SIGSTOP. Real Finder navigation and separate host application suite ran while stopped. See timing below |
| PASS | Retained model | Peer ERT 5/5. Multi-surface state, scene input, stale rejection, reconnect and SVG raster checks use private IPC |
| ENVIRONMENT-BLOCKED | Full kernel and editor | 109/111 kernel tests, 1845 checks, 0 assertion failures and 2 bind errors. ERT 66/67, lispm-kernel-agent-effect-rpc-and-socket-reconnect could not obtain its socket |
| ENVIRONMENT-BLOCKED | Filesystem integration | AF_UNIX bind returned EPERM. Lifecycle 2, IPC 7, LDS 4, desktop 4, plus host-filesystem and app-filesystem blocked. Listener ownership, reconnect, permissions and cleanup require retest |
| ENVIRONMENT-BLOCKED | GUI | Graphical launcher hit bind denial before GUI exercise. No visual, mouse, input-to-presentation or native window confirmation |
| FAIL | All non-editor functions outside primary | Optional desktop integrations and some menus remain local. See Applications.md. The launcher still uses the primary as session lifetime owner |
| UNVERIFIED | Resource safety and parity | Combined idle RSS below 1 GB, prolonged fault churn, absence of orphan descendants, window geometry and full AppKit compatibility |

The validator returns nonzero under these restrictions. Private socketpairs never count as filesystem passes. Early runs uncovered a test variable collision after SIGSTOP and a missing load path for the App Manager test. Both were corrected. The first fixture expected Clock.lapp while installation uses org.lispm.clock.lapp. Production manifests were unchanged.

## Performance and memory

Run sh runtime/lds/compare.sh ../fresh-directory in a clone from the Git bundle. Raw JSONL is in runtime/lds/results/apps. The file final.jsonl denotes iv-app-base, complete.jsonl the new local kernel and governed.jsonl the new kernel with a pool. Five alternating rounds. Median kernel startup, throughput, heap and timeout. Echo percentiles are pooled nearest ranks over 150 samples per configuration. These are kernel service timings, excluding actual GUI presentation and host launch.

| Configuration | jobs/s | startup ms | heap bytes | echo p50/p95/p99 ms | timeout ms |
|---|---:|---:|---:|---|---:|
| Complete 4bc9c5a |307.451|18.783|43302320|.305/.592/.873|50.510|
| Application local |307.539|18.459|43290368|.276/.605/1.021|50.561|
| Application pooled |300.310|17.264|43290368|.304/.621/1.929|50.512|

Local throughput was effectively unchanged (+0.03%). Local p99 increased by 0.148 ms. The pooled path was 2.32% below the old local path. This compares different admission settings. It cannot isolate a host regression. First startup samples reached 985.5 and 325.8 ms respectively. Tail evidence is sparse. No claims of speedup.

Five fresh batch processes per component, median load through exit including garbage collection, and median Darwin wait4 peak RSS bytes. The old checkout used the same harness without the unavailable shared runtime. The viewer proxy loads Finder only. The host proxy excludes graphical AppKit, its IPC link and lazy worker kernel.

| Component | Complete ms / bytes | Review ms / bytes |
|---|---|---|
| Desktop library |513.60 / 62701568|534.40 / 62930944|
| Finder library |126.76 / 30736384|118.66 / 30801920|
| Shared host |absent|103.59 / 28360704|

The additional batch host peaked at about 27.0 MiB. Separate peaks are not additive idle measurements. The executor denied /bin/ps. To collect ten live process-tree samples, start retained mode from the installed directory in a graphical session and wait for the windows to settle.

~~~sh
LISPM_LDS=retained sh "Start LispM.command" &
session=$!
sleep 20
python3 -IB runtime/lds/app_memory.py "$session"
~~~

Confirm retained mode actually started. Repeat for the prior version using the same absolute script path. Summed RSS includes shared pages more than once. It can miss reparented workers. Check Activity Monitor and compare the process list again after quitting.

## Native acceptance

Extract the source, enter LispM-PreNative and run the command below with cached dependencies and Xcode tools. The script uses a temporary HOME, builds via check-pre-native.sh, records failures separately and exits nonzero if a required step fails. The separately provided script must stay in runtime/lds. Use a logged-in test account.

~~~sh
LISPM_EMACS=/Applications/Emacs.app/Contents/MacOS/Emacs sh runtime/lds/validate-macos.sh --gui
~~~

Set LISPM_SOAK=1 for the optional longer mix. Confirm the graphical fixture opens Stickies while the primary is stopped, changes Finder directories, routes keyboard and synthetic mouse events, restores LDS and resumes without stale execution. Separately compare both launch paths on the same profile backup. Check menus, colors, window movement, chooser cancel and selection, attachment lifetime, app authorization refusal, input after reconnect, save prompts and a clean restart. Inspect sockets after exit. A successful fixture alone cannot certify user experience parity.

## Final integrated run

The final --gui run exited 1. Batch suspension passed at 60.002 s. Sixty input, poll and SVG decode cycles measured 3.567 / 5.239 / 5.696 ms at p50 / p95 / p99. Worker echoes at seconds 3 and 45 were 0.606 and 0.868 ms. Desktop service recovery took 409.90 ms and LDS recovery 969.44 ms. Finder opened a folder and went back. The installed four-runtime test completed during suspension in 2.053 s. Retained checks passed 8/8 and mixed workload passed. No graphical presentation result was obtained. Filesystem failures above remain open.

## Launcher regression hotfix

Reproduced ModuleNotFoundError for budget with isolated Python at c80fcab.
The fixed entry point passed the import-only check using Python -IB directly,
via Start LispM.command, and via the shell entry point from /tmp.
A full shell startup attempt with /usr/bin/true as the disposable editor fixture
reached the filesystem listener and hit EPERM. The compatibility fallback exited 0.
That result verifies the startup import fix and fallback path, not a graphical session.
The native acceptance limitations above remain in force.

## NS guide crash mitigation

Input: user macOS crash report, Emacs 31.1, main-thread EXC_BAD_ACCESS
at 0x8 in face_for_font under window_text_pixel_size, seq-map-indexed
and timer handling. The matching LispM code is guide fit, with a
related measurement in guide render. The NS-only workaround removes
both calls while preserving the original path elsewhere.

PASS: three new focused ERT checks (NS fit/render avoids the native
measurement, parent height clamp, other backends retain measurement).
PASS: existing guide tests 11/11. ENVIRONMENT-BLOCKED: isolated
graphical guide probe returned SIGABRT (exit -6), and clean graphical
Emacs -Q with only kill-emacs also returned -6 in this executor.
Batch Emacs 31.1 works. No confirmation of the user crash fix in a
real graphical session yet. See Applications.md for the native probe.
