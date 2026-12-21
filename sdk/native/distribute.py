# SPDX-License-Identifier: AGPL-3.0-or-later
"""Assemble the SDK checkpoint from a clean Git revision and built native products."""

from pathlib import Path
import shutil, subprocess, sys

root = Path(__file__).resolve().parents[2]
dest = Path(sys.argv[1]).resolve()
dest.mkdir()
dist = dest / "arm64"


def git(*args):
    return subprocess.check_output(["git", *args], cwd=root)


if git("status", "--porcelain"):
    raise SystemExit("commit the source first")
ref = git("rev-parse", "HEAD").decode().strip()
(dest / "REVISION").write_text(ref + "\n")
git("archive", "--format=zip", "-o", str(dest / "source.zip"), ref)
# Keep the shallow boundary. A conventional bundle omits this metadata.
history = str(dest / "history.git")
git("init","--bare","--quiet",history)
git("-C",history,"fetch","--no-write-fetch-head","--no-tags","--update-shallow",root.as_uri(),
    "refs/heads/work/spatial:refs/heads/work/spatial",
    "refs/heads/baseline-freeze-e51328c:refs/heads/baseline-freeze-e51328c",
    "refs/heads/baseline-contained-b0382bd:refs/heads/baseline-contained-b0382bd",
    "refs/heads/work/sdk-closure:refs/heads/work/sdk-closure",
    "refs/heads/baseline-gen1-a8c6460:refs/heads/baseline-gen1-a8c6460",
    "refs/heads/sdk-baseline-683e51d:refs/heads/sdk-baseline-683e51d",
    "refs/heads/sdk-baseline-b95cbc0:refs/heads/sdk-baseline-b95cbc0")
git("-C",history,"symbolic-ref","HEAD","refs/heads/work/spatial")
git("-C",history,"fsck","--full")
shutil.rmtree(Path(history)/"hooks",ignore_errors=True)
subprocess.run(
    [sys.executable, "-IB", root / "runtime/lds/native/package.py", dist], check=True
)
for name in (
    git(
        "ls-files",
        "sdk/native",
        "runtime/launch/lapp.py",
        "runtime/launch/supervisor.py",
        "sdk/LICENSE",
        "runtime/kernel/LICENSE",
        "AGENTS.md",
    )
    .decode()
    .splitlines()
):
    (dist / name).parent.mkdir(exist_ok=True, parents=True)
    shutil.copy2(root / name, dist / name)
subprocess.run([dist / "sdk/native/lispm", "examples", dist / "Examples"], check=True)
shutil.copyfile(root / "sdk/native/README.md", dest / "README.md")
shutil.copyfile(root / "AGENTS.md", dest / "AGENTS.md")
subprocess.run([dist/"sdk/native/lispm","essential",dist/"Essential"],check=True)
launcher=dist/"Start Gen1.command"
launcher.write_text("""#!/bin/sh
set -eu
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export LISPM_APP_HOME="$HOME/.lispm/freeze-preview"
sdk/native/lispm install-essential Essential
exec sdk/native/lispm desktop
""")
launcher.chmod(0o755)
shutil.copy2(root/"sdk/native/USER-GUIDE.md",dest)

review=dist/"Review Platinum.command"
review.write_text(launcher.read_text().replace("lispm desktop","lispm run org.lispm.finder org.lispm.controlpanels org.lispm.calculator org.lispm.textedit"))
review.chmod(0o755)
shutil.copy2(root/"sdk/native/ACCEPTANCE.md",dest)

isolated=dist/"Isolated Review.command"
isolated.write_text(review.read_text().replace("freeze-preview","freeze-review"))
isolated.chmod(0o755)
for test in (root/"runtime/ipc").glob("test_*.py"):
    shutil.copy2(test,dist/"runtime/ipc"/test.name)
shutil.copy2(root/"sdk/native/validate-host.command",dist/"Validate Host.command")
for dependency in ("runtime/desktop/test_desktop.py","runtime/desktop/desktop-service.lisp",
                   "runtime/kernel/src/json.lisp","runtime/lds/test_lds.py"):
    (dist/dependency).parent.mkdir(parents=True,exist_ok=True)
    shutil.copy2(root/dependency,dist/dependency)
