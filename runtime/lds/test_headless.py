"""Disposable macOS GUI probe using the production application command."""
import asyncio as a
import sys,os,tempfile
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from launch import application_command,application_environment,ROOT,HERE,stop_child
async def test(root):
    env=application_environment(dict(os.environ,HOME=str(root),LISPM_APP_HOME=str(root),
        LISPM_IV_ROOT=str(ROOT),LISPM_LDS_TEST=str(root)))
    env.pop("LISPM_LDS_ENDPOINT",None)
    cmd=application_command(env.get("LISPM_EMACS","/Applications/Emacs.app/Contents/MacOS/Emacs"))
    for cycle in range(2):
        p=await a.create_subprocess_exec(*cmd,"--load",str(HERE/"test_headless.el"),env=env,cwd=ROOT)
        try:
            if await a.wait_for(p.wait(),30):
                raise RuntimeError("NS application host exit %s"%p.returncode)
        finally:
            await stop_child(p)
    print("PASS two NS startups, explicit frame open/close, hidden control at sampled checkpoints")
if __name__=="__main__":
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
        a.run(test(Path(tmp)))
