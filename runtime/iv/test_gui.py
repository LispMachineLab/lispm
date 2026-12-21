# SPDX-License-Identifier: AGPL-3.0-or-later
import time, os, signal, subprocess, tempfile
from pathlib import Path

root=Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory() as home:
    env=dict(os.environ, HOME=home,LISPM_IV_ROOT=str(root),LISPM_APP_HOME=home)
    with subprocess.Popen(["emacs","-Q","--batch","--eval",'(progn (write-region "ok" nil (expand-file-name "~/ready")) (sleep-for 30))'],
                          env=env) as emacs:
        try:
            for _ in range(50):
                if (Path(home)/"ready").exists():
                    break
                time.sleep(.1)
            else:
                raise RuntimeError("Emacs startup")
            emacs.send_signal(signal.SIGSTOP)
            assert os.WIFSTOPPED(os.waitpid(emacs.pid,os.WUNTRACED)[1])
            print("Stopped disposable batch Emacs",flush=True)
            subprocess.run([root/"runtime/iv/Monitor.lapp/Contents/Monitor","--probe"],
                           env=env,timeout=15,check=True)
            result=subprocess.run([root/"runtime/iv/Monitor.lapp/Contents/Monitor","--self-test"],
                                env=env,timeout=9,stdout=subprocess.PIPE,check=True)
            print(result.stdout)
            assert b"visible window" in result.stdout
        finally:
            emacs.send_signal(signal.SIGCONT)
            emacs.terminate()
