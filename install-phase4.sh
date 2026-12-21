#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
cd "$(dirname "$0")"
destination=${1:-"$HOME/Applications/LispM-RMR-IV"}
python3 -I - "$destination" <<'PY'
from pathlib import Path
import hashlib, shutil, stat, sys, os, subprocess, tempfile, platform
if sys.version_info < (3,9):
    sys.exit("Python 3.9 or later required")
root=Path.cwd()
dest=Path(sys.argv[1]).expanduser()
if not dest.is_absolute() or dest.exists() or dest.is_symlink() or root in dest.resolve().parents:
    sys.exit("Choose a new absolute destination outside the source folder")
manifest=Path("runtime/launch/release/SHA256SUMS")
if not manifest.is_file():
    sys.exit("Install from the release ZIP. For Git builds see PHASE-IV.md")
dest.parent.mkdir(parents=True,exist_ok=True)
stage=Path(tempfile.mkdtemp(prefix=".lispm-",dir=dest.parent))
try:
    for row in manifest.read_text().splitlines():
        digest,filename=row.split("  ",1)
        source=Path(filename)
        if (source.is_absolute() or ".." in source.parts or source.is_symlink()
                or root not in source.resolve().parents or not source.is_file()):
            sys.exit("Invalid release member: "+filename)
        target=stage/source
        target.parent.mkdir(parents=True,exist_ok=True)
        shutil.copy2(source,target)
        if hashlib.sha256(target.read_bytes()).hexdigest()!=digest:
            sys.exit("Checksum failure: "+filename)
    shutil.copy2(manifest,stage/manifest)
    kernel=stage/"runtime/kernel/build/lispm-kernel"
    if (sys.platform,platform.machine())!=("darwin","arm64"):
        sys.exit("This preview requires macOS arm64")
    kernel.chmod(0o755)
    (stage/"Start LispM.command").chmod(0o755)
    # Exercise the same isolated Python entry point used by the installed launcher.
    subprocess.run(["/bin/sh", str(stage/"Start LispM.command"), "--check"],
                   cwd=stage, env=dict(os.environ,LISPM_LDS="retained"),
                   check=True,timeout=10)
    result=subprocess.run([str(kernel)],input="(quit)\n",text=True,capture_output=True,timeout=10,check=True)
    if ":rmr-v3" not in result.stdout:
        sys.exit("Missing native v3 capability")
    monitor=stage/"runtime/iv/Monitor.lapp/Contents/Monitor"
    monitor.chmod(0o755)
    (stage/"RMR Monitor.command").chmod(0o755)
    subprocess.run([monitor,"--probe"],env=dict(os.environ,LISPM_IV_ROOT=str(stage),
                   LISPM_APPLICATION_ID="org.lispm.monitor"),check=True,timeout=20)
    dest.mkdir()
    try:
        stage.rename(dest)
    except BaseException:
        dest.rmdir()
        raise
    print("Installed",dest)
    print("Open",dest/"Start LispM.command")
finally:
    if stage.exists():
        shutil.rmtree(stage)
PY
