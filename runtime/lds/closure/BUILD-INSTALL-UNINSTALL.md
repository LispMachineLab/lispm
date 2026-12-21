# Apple Silicon macOS
Use graphical GNU Emacs 31.1, Python 3, SBCL, Command Line Tools and original LispM dependencies. From source run make -C runtime/kernel all compile then sh runtime/iv/build.sh. From the arm64 archive enter LispM-IV and use a fresh destination.
~~~
sh install-phase4.sh "$HOME/Applications/LispM-IV-Review"
cd "$HOME/Applications/LispM-IV-Review"
sh "Start LispM.command"
~~~
Use original Shut Down or M-x iv-system-shutdown. After all owners exit, sh runtime/lds/uninstall.sh archives a verified installation. Preserve custom.el and personal.el and back up application data before upgrades. A modified install may fail checksum verification. Keep previous installation for rollback.
From disposable copies in a logged-in session run
~~~
sh runtime/lds/validate-macos.sh --gui
sh runtime/lds/validate-original-desktop.sh /absolute/upstream-copy /absolute/new-results
sh runtime/lds/endurance.sh 86400 /absolute/new-load-results SUPERVISOR_PID
~~~
Use 90, 3600, 21600 or 86400 seconds. Omit PID for a standalone private workload. With PID the existing GUI session is observed separately. The workload does not drive that GUI. Keep the machine awake. Run compare.sh with a new output directory and measure-ipc.sh in the bundle checkout for benchmark reproduction.
