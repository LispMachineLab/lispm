# LispM Workstation • SDK 1.0 engineering checkpoint

This is a development build for macOS arm64, tested with SBCL 2.6.11 and Python 3.9.6. It is ad hoc signed. Use only locally trusted code. Install Emacs for the editor example and the full validation suite. Other SDK programs and the desktop run without it. The desktop launcher starts the original native desktop. Use Start Gen1.command for the integrated session and the lambda menu for Essential apps. See ACCEPTANCE.md for current limits.

## Run the examples

From the extracted package, enter arm64. The validation scripts create isolated temporary homes and remove their test data. Run the second command from a graphical login.

    sdk/native/validate.sh
    sdk/native/validate.sh gui

For persistent use, choose a fresh home and run the following in the same shell. The last switch permits the Monitor's bundled numeric worker. Omit the switch to disable it.

    export LISPM_APP_HOME="$HOME/.lispm-sdk-preview"
    for bundle in Examples/*/build/*.lapp; do sdk/native/lispm install "$bundle"; done
    sdk/native/lispm run --allow-worker org.example.counter org.example.canvas org.example.monitor org.example.editor

Use Special > Shut Down to terminate the session. The Editor uses its own Application Support/Document.txt. Open it before appending. Reopen reloads the saved file. Inspect .esl-recovery separately for unsaved edits. Uninstall with sdk/native/lispm uninstall org.example.editor. This moves the bundle to Trash and preserves support data. Use update PATH or rollback ID for an existing application.

To install the entire distribution into a new directory use python3 -IB install.py install NEW_DIRECTORY from arm64. Use the same original copy with uninstall NEW_DIRECTORY to remove an unchanged installation. Keep projects outside the installation.

## Develop a program

    cli="$PWD/sdk/native/lispm"
    cd "$HOME"
    "$cli" new Example
    cd Example
    "$cli" build
    "$cli" validate
    "$cli" test
    "$cli" run
    "$cli" package

The last command produces build/Example.lapp. Run without IDs and test use temporary installations. Install first and launch by ID to keep data. Edit main.lisp and Info.json together. See sdk/native/examples for the actual sources. The loader validates non-executable schema 1, checks file hashes when supplied, resolves installed dependencies and stages installs atomically. Hashes detect changes but do not authenticate the author. The CLI reuses verified unchanged builds. FASLs embed toolchain and path information. Rebuild from source for other SBCL versions. Byte-identical independent builds remain unverified.

## Programming and API reference

Use CL, LISPM.SDK and LSI as in Counter.lisp. The entry script loads compiled files and calls run. Reserve stdout for the adapter. Write diagnostics to stderr.

- define-application CLASS accepts :identifier STRING, :interface SYMBOL and :initial (KEY VALUE ...). define-method (CLASS :message) (args...) defines a CLOS method with self. send dispatches messages. Lifecycle messages are :initialize, :launch, :active, :background, :recovered (epoch) and :terminate. Abrupt crashes skip Lisp cleanup.
- (state KEY) is setf-able. watch takes keys and a zero-argument callback and returns a disposer. derive writes a key from a list of dependencies and a function. batch coalesces updates. Watchers are scoped to the application, capped at 128. Do not mutate widgets off the event thread.
- define-window NAME (TITLE WIDTH HEIGHT) returns a widget from its body. show-window accepts :parent and returns a local number. window-command ID OP [X Y] supports :move, :size, :focus, :show, :hide, :min, :restore, :workspace and :close. The main window starts at 1. The shared retained catalog permits seven application scenes plus desktop.
- column, row, grid, split, group-box, toolbar and status-bar compose widgets. label binds keywords. button accepts a command keyword or function and :enabled. checkbox, radio, tabs, slider, progress-bar and text-field bind keys. See sdk.lisp for list-view, table-view, tree-view, scroll-view, menu, context-menu, dialog and show-alert. canvas accepts (lambda (x y w h) ...) and an optional event handler. Draw with rect. Text input supports basic characters and backspace.
- define-workload NAME :job :wait|:echo|:worker accepts :class, :cost and :priority. submit takes a workload symbol, unsigned integer, optional :chunks, :ttl in ms, :dependencies, :parent, :on-progress and :on-complete. Callbacks receive a task. Inspect status, progress, result and task-id. cancel requests cancellation. await is forbidden in UI callbacks. with-task-scope () cancels on lexical exit. The default application scope cancels at disconnect. define-workflow NAME (ID WORKLOAD VALUE PREDECESSORS...) binds backward edges only. Independent branches are submitted immediately. See macros.lisp. statistics returns a formatted kernel sample asynchronously. capabilities lists granted names.
- edit OP CALLBACK [TEXT] supports :open, :insert at end, :read up to 4096 characters, :undo, :redo, :save, :close and :recover from disk. Results are text or revision, except close. Each app gets an on-demand ESL endpoint.
- A trusted worker is Contents/Executables/worker.lisp, copied from worker.lisp. It receives one unsigned integer, emits up to 64 lines of P followed by a space and an integer, then R and a result in the same format. Only a zero exit with a valid answer succeeds. Worker jobs are leaves because kernel exec completion alone does not imply a successful exit.

## Architecture and trust boundary

The original Elisp control, geometry and drawing ports in runtime/lds/native/appkit.lisp supply pointer capture, grid operations and bevels. sdk/native/sdk.lisp adds CLOS views, composed controls and scoped observation inspired by lispm-ui-frp.el. The forms, palette, text, menu, icon and command libraries remain partial migration sources. The native bridge only forwards input and paints decoded operations. No new scheduler, display server, supervisor or IPC broker is installed.

LSI maps numeric messages through host.py into existing Unified IPC v1. private.py binds the application, instance and grants before hello. Broker task.discover, task.submit, task.status and task.cancel use contract 1, epoch, monotonic submission sequence and opaque task IDs. Submission acknowledges transport. Inspection samples running and blocked tasks. Short tasks may go directly to terminal. Status carries bounded progress snapshots. Deadlines, cancellation, lost and unknown outcomes never authorize automatic replay. Cost is scheduler credit. The supervisor creates a private pool per desktop session.

Manager policy permits only named low-privilege operations intersected with requested capabilities. No client-selected executable, eval, foreign window ID or system flag is accepted. The opt-in worker runs using the existing RMR exec reactor. All app processes still have normal host-user access. This is not an OS sandbox. Trusted legacy endpoints remain separate. Only run code you trust, including during compilation.

SDK 1.0 preview, protocol 1 and schema 1 may evolve. Changes should be additive within a service version. Negotiate new incompatible versions before retiring old calls. No FASL ABI guarantee.

## Restore and retest

From the package root run git clone --no-local history.git recovered and git -C recovered switch -c rollback origin/sdk-baseline-b95cbc0. The supplied Git history preserves the original shallow boundary. source.zip contains all tracked code at REVISION. See AGENTS.md for builds and incomplete work. Run sdk/native/soak.sh 15m, 1h, 6h or 24h for the private two-client workload. For the separate desktop endurance runner use python3 -IB runtime/lds/native/endurance.py 3600 from the distribution. Store logs outside the install.
