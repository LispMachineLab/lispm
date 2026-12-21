# SPDX-License-Identifier: AGPL-3.0-or-later
"""Build a fresh native-only review tree. No recursive application discovery."""
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
FILES = {
    "": "LICENSE",
    "runtime/kernel/build": "lispm-kernel",
    "runtime/ipc": "broker.py client.py protocol.py private.py",
    "runtime/lds": "budget.py frames.py retained.py scene.py lds.py",
    "runtime/lds/native": "appkit.lisp desktop.lisp draw.lisp run.lisp surface.lisp profile_store.py desktop_runtime.py README.md accept.py session_usage.py integration.py windows-test.py endurance.py test_transport.py input-test.py esl-test.py",
    "runtime/lds/native/build": "bridge art.lisp input-test framing-test",
    "runtime/lds/esl": "backend.el backend.py core.el lsi.py",
}


def build(destination):
    destination.mkdir()
    for folder, names in FILES.items():
        for name in names.split():
            target = destination / folder / name
            target.parent.mkdir(exist_ok=True, parents=True)
            shutil.copyfile(ROOT / folder / name, target)
            if name in {"bridge","lispm-kernel","input-test","framing-test"}:
                target.chmod(0o755)
                subprocess.run(["lipo","-verify_arch","arm64",str(target)],check=True)
    native=Path(__file__).parent
    shutil.copy2(native/"Validate Native Foundation.command",destination)
    (destination/"REVISION").write_bytes(subprocess.check_output(["git","rev-parse","HEAD"],cwd=ROOT))
    app=destination/"LispM.app"/"Contents"
    (app/"MacOS").mkdir(parents=True)
    (app/"Info.plist").write_bytes(plistlib.dumps(dict(CFBundleExecutable="LispM",
        CFBundleIdentifier="org.lispm.foundation.review",CFBundleName="LispM",CFBundleDisplayName="LispM",
        CFBundlePackageType="APPL",CFBundleVersion="1",NSHighResolutionCapable=True)))
    shutil.copy2(native/"build/bridge",app/"MacOS/LispM")
    subprocess.run(["lipo","-verify_arch","arm64",str(app/"MacOS/LispM")],check=True)
    # Bind Info.plist and the actual bundle ID, replacing the linker's
    # provisional "bridge" identifier. No developer certificate is used.
    subprocess.run(["codesign","--force","--sign","-","--identifier",
                    "org.lispm.foundation.review",str(app.parent)],check=True)
    subprocess.run(["codesign","--verify","--strict",str(app.parent)],check=True)
    notices = Path(shutil.which("sbcl")).resolve().parents[1]/"share/doc/sbcl"
    for name in ("COPYING","CREDITS"):
        shutil.copyfile(notices/name, destination/("SBCL-"+name))
    launcher = destination / "Validate Native Desktop.command"
    launcher.write_text('''#!/bin/sh
set -eu
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
command -v sbcl >/dev/null || { echo "SBCL required" >&2; exit 2; }
exec python3 -IB runtime/lds/native/desktop_runtime.py "$@"
''')
    launcher.chmod(0o755)
    shutil.copy2(launcher,destination/"Start Native Desktop.command")
    shutil.copy2(Path(__file__).with_name("install.py"),destination/"install.py")
    with tempfile.TemporaryDirectory() as tmp:
        for exe in ("sbcl","python3"):
            (Path(tmp)/exe).symlink_to(shutil.which(exe))
        env = dict(HOME=tmp,PATH=tmp,LANG="en_US.UTF-8")
        subprocess.run([str(Path(tmp)/"python3"),"-IB","-c",
            "import sys,asyncio;sys.path.insert(0,'runtime/lds/native');"
            "from desktop_runtime import run;sys.path.append(sys.argv[1]);"
            "from slice import check;asyncio.run(run(True,check))",str(Path(__file__).resolve().parent)], cwd=destination,env=env,timeout=30,check=True)
    print("PASS clean native distribution without legacy apps or Emacs on PATH")


if __name__=="__main__":
    build(Path(sys.argv[1]).resolve())
