# SPDX-License-Identifier: AGPL-3.0-or-later
"""Observe the compatibility session without discarding unsaved buffers."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import threading

ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/"runtime/launch"))
import supervisor


def observe(command, interval=5, grace=60, timeout=20):
    with tempfile.TemporaryDirectory(prefix="lispm-session-") as folder:
        pulse=Path(folder)/"pulse"
        pulse.touch()
        stamp=pulse.stat().st_mtime_ns
        state="starting"
        deadline=time.monotonic()+grace
        journal=Path(os.getenv("LISPM_APP_HOME",Path.home()/".lispm/user"))/"Logs/session-iv.jsonl"
        child=subprocess.Popen(command,env=dict(os.environ,LISPM_IV_PULSE=str(pulse),
                                                LISPM_IV_ROOT=str(ROOT)))

        def report(event, code=None):
            print("LispM",child.pid,event,code if code is not None else "",file=sys.stderr,flush=True)
            try:
                journal.parent.mkdir(parents=True,exist_ok=True)
                supervisor.event(journal,state=event,pid=child.pid,code=code)
            except OSError as error:
                print(error,file=sys.stderr)

        report(state)
        stopped=threading.Event()
        def wait():
            child.wait()
            stopped.set()
        threading.Thread(target=wait,daemon=True).start()
        while not stopped.wait(interval):
            now=time.monotonic()
            try:
                current=pulse.stat().st_mtime_ns
            except OSError:
                current=stamp
            if current!=stamp:
                stamp=current
                deadline=now+timeout
                if state!="responsive":
                    state="responsive"
                    report(state)
            elif now>deadline and state!="unresponsive":
                state="unresponsive"
                report(state)
        result=child.returncode
        report("exited",result)
        return result if result>=0 else 128-result


if __name__=="__main__":
    sys.exit(observe([sys.argv[1],"--init-directory",str(ROOT/"desktop"),
                      "--load",str(ROOT/"runtime/iv/heartbeat.el")]))
