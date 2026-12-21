"""Disposable primary only. Exercise TextEdit under suspension and after death."""
import os,subprocess as sp,signal,tempfile,time
from pathlib import Path
here=Path(__file__).resolve().parent
with tempfile.TemporaryDirectory() as tmp:
    env=dict(os.environ,HOME=tmp,LISPM_LDS_ENDPOINT=tmp+"/current")
    p=sp.Popen(["emacs","-Q","--batch","-l",str(here.parent/"primary.el"),"--eval",
        '(progn (with-temp-file "~/ready" (insert "1")) (while t (accept-process-output nil .2)))'],env=env)
    try:
        for _ in range(100):
            if Path(tmp,"ready").exists(): break
            time.sleep(.05)
        else: raise RuntimeError("primary startup")
        p.send_signal(signal.SIGSTOP)
        assert os.WIFSTOPPED(os.waitpid(p.pid,os.WUNTRACED)[1])
        start=time.monotonic()
        sp.run(["sh",str(here/"run.sh")],check=True,timeout=30)
        time.sleep(max(0,60-time.monotonic()+start))
        assert p.poll() is None
        print("Stopped seconds",time.monotonic()-start,flush=True)
    finally:
        if p.poll() is None:
            p.send_signal(signal.SIGCONT)
            p.kill()
        p.wait()
    sp.run(["sh",str(here/"run.sh")],check=True,timeout=30)
