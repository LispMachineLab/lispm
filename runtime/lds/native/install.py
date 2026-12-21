# SPDX-License-Identifier: AGPL-3.0-or-later
"""Install in a fresh folder. Uninstall only unchanged manifest entries."""
import hashlib
import json
from pathlib import Path
import shutil
import sys
import os

ROOT=Path(__file__).resolve().parent
MANIFEST=".native-foundation-v1.json"

def manifest(root):
    result={}
    for item in root.rglob("*"):
        if item.is_symlink(): raise ValueError("refusing symlink")
        if item.is_file() and item!=root/MANIFEST:
            result[str(item.relative_to(root))]=hashlib.sha256(item.read_bytes()).hexdigest()
    return result

def install(dest):
    if ROOT in dest.resolve().parents or (ROOT/MANIFEST).exists() or not (ROOT/"Start Native Desktop.command").is_file():
        raise ValueError("run the installer from the unpacked distribution, outside the destination")
    files=manifest(ROOT)
    dest.mkdir(mode=0o700)
    for name in files:
        target=dest/name
        target.parent.mkdir(parents=True,exist_ok=True)
        shutil.copy2(ROOT/name,target)
    if manifest(dest)!=files: raise RuntimeError("copy mismatch")
    (dest/MANIFEST).write_text(json.dumps(files,sort_keys=True))

def uninstall(dest):
    if dest.is_symlink() or (dest/MANIFEST).is_symlink(): raise ValueError("refusing symlink")
    files=json.loads((dest/MANIFEST).read_text())
    if files!=manifest(ROOT) or files!=manifest(dest):
        raise ValueError("unexpected changes, preserving installation")
    for name in files: (dest/name).unlink()
    (dest/MANIFEST).unlink()
    for folder in sorted({p for p in dest.rglob("*") if p.is_dir()},reverse=True):
        if any((dest/n).is_relative_to(folder) for n in files):
            try: folder.rmdir()
            except OSError: pass
    if not any(dest.iterdir()): dest.rmdir()

if __name__=="__main__":
    if len(sys.argv)!=3 or sys.argv[1] not in ("install","uninstall"):
        raise SystemExit("python3 -IB install.py install|uninstall NEW_DIRECTORY")
    dest=Path(os.path.abspath(sys.argv[2]))
    (install if sys.argv[1]=="install" else uninstall)(dest)
