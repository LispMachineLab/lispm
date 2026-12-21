# LispM Native RMR III · Apple Silicon preview

Independent development fork of [LispMachineLab/lispm](https://github.com/LispMachineLab/lispm), upstream 0c11a3a5ce3f2e6dd565304c4606b0e41c8c5614, based on working Phase II commit 52f90aa37ba80550dbc79fe333e94d18dec7e956. All Git-tracked files matched the supplied Phase II tree. Branch feature/native-rmr-iii lives in a separate worktree. Original authors, notices and AGPL licensing retained. See [bundle specification](runtime/launch/BUNDLES.md), [runtime API](runtime/launch/ARCHITECTURE.md) and [verification](runtime/launch/release/RESULTS.md).

## Install alongside Phase II

Use the extracted LispM-III folder. macOS arm64 needs graphical GNU Emacs 30.1+ with SVG, the normal LispM dependencies and Python 3.9+ for bundle support and installation. First launch may require internet, authentication and the original package setup. A native SBCL kernel is included. Install SBCL for the Common Lisp example and source builds. This is a development distribution without Developer ID notarization.

~~~sh
shasum -a 256 -c runtime/launch/release/SHA256SUMS
sh install-phase3.sh
cd "$HOME/Applications/LispM-RMR-III"
sh "Start LispM.command"
~~~

The installer refuses an existing destination. An absolute alternative path can be supplied. The command file starts the upstream Emacs desktop. Set LISPM_EMACS to a different GUI executable if needed. You can also launch directly with `/Applications/Emacs.app/Contents/MacOS/Emacs --init-directory "$PWD/desktop"`. The normal desktop kernel preference must be on for managed work. Explicit upstream download pins cannot cover the new source. Leave lispm-kernel-program-source at its Phase II default of build. Check `(lispm-kernel-feature-p (lispm-kernel-desktop-runtime) :rmr-v3)` in Emacs.

Phase II files stay in place. The two desktops can share user settings and the Emacs server name. Quit one before running the other in the same profile. For separate test data use a private account or a temporary HOME. To return to II quit III and start II as usual. Removing the III program folder leaves application data intact.

## First bundle

Open the desktop Apps manager and choose **.lapp…**, then **install**. Choose `runtime/launch/examples/Notes.lapp` in the installed tree. Alternatively use `M-x lispm-lapp-manage` or open the directory in LispM Finder. After discovery choose **Local Notes** from Applications and approve only if you trust the source. Edit and save using normal Emacs commands. It writes Notes.txt in its own Application Support directory. The optional Match Counter delegates a local search to native RMR. Time Stamp runs an independent SBCL process and writes timestamps.txt with a receipt. No examples auto-install.

From the installed root the equivalent command is

~~~sh
python3 -I runtime/launch/lapp.py install runtime/launch/examples/Notes.lapp
~~~

Use `M-x lispm-lapp-refresh` if file notification is unavailable. Close running bundles with `M-x lispm-lapp-close` before changing versions. Management actions include validate, install, update, rollback, uninstall, repair and independent instance status. The existing App Store and legacy apps keep their own installation flows.

## Build from source

Use GNU Make, SBCL (tested 2.6.11), a C compiler, Emacs (tested 31.1), Python 3.9+ and the upstream desktop's packages.

~~~sh
make -B -C runtime/kernel all
make -C runtime/kernel compile test-native-rmr
python3 -B runtime/launch/test_launch.py
~~~

The ZIP carries a full patch series against upstream and a smaller phase3.mbox from Phase II in runtime/launch/release. Apply either appropriate series on a clean branch with git am, never both. REVISION records the source commit. The packaged Mach-O, SBCL notices, patch series, installer manifest and release identity are archive additions. Rebuilding changes binary bytes. Verify checksums before rebuilding. Historical benchmark reports refer only to earlier versions.
