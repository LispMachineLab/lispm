"""Essential isolated lifecycle tests. Run with python3 -B test_launch.py."""
# SPDX-License-Identifier: AGPL-3.0-or-later
import json, os, shutil, subprocess, sys, tempfile, unittest, time
from pathlib import Path
from recover import reconstruct
HERE=Path(__file__).resolve().parent
KERNEL=HERE.parent/"kernel"/"build"/"lispm-kernel"

class Launch(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name)
        self.env=dict(os.environ,LISPM_APP_HOME=str(self.root))
        self.tool=[sys.executable,"-I",str(HERE/"lapp.py")]
        self.notes=self.root/"Sample.lapp"
        shutil.copytree(HERE/"examples/Notes.lapp",self.notes)
        self.key="org.lispm.notes"

    def cmd(self,*args,fail=False):
        p=subprocess.run(self.tool+list(args),env=self.env,capture_output=True,text=True,timeout=12)
        self.assertEqual(p.returncode!=0,fail,p.stdout+p.stderr)
        return json.loads(p.stdout)

    def modify(self,**fields):
        info=self.notes/"Info.json"
        info.write_text(json.dumps(dict(json.loads(info.read_text()),**fields)))

    def test_update_rollback_and_data(self):
        self.cmd("install",self.notes)
        data=Path(self.cmd("prepare",self.key)["support"])/"user.txt"
        data.write_text("preserve")
        self.modify(version="1.1.0")
        self.assertEqual(self.cmd("update",self.notes)["apps"][0]["version"],"1.1.0")
        self.assertEqual(self.cmd("rollback",self.key)["apps"][0]["version"],"1.0.0")
        self.cmd("uninstall",self.key)
        self.assertEqual(data.read_text(),"preserve")
        self.assertEqual(self.cmd("repair")["apps"],[])
        self.assertEqual(self.cmd("rollback",self.key)["apps"][0]["id"],self.key)

    def test_recover_interrupted_swap(self):
        self.cmd("install",self.notes)
        nonce="1"*32
        (self.root/"Applications"/(self.key+".lapp")).rename(self.root/"Trash"/(self.key+"-"+nonce+".lapp"))
        (self.root/"Caches/lapp-transaction.json").write_text(json.dumps(dict(id=self.key,nonce=nonce)))
        (self.root/"Caches/lapp-index.json").write_text("corrupt")
        self.assertEqual(self.cmd("repair")["apps"][0]["id"],self.key)

    def test_reject_unsafe(self):
        (self.notes/"bad").symlink_to("/tmp")
        self.cmd("install",self.notes,fail=True)
        (self.notes/"bad").unlink()
        self.modify(entry="Contents/../Info.json")
        self.cmd("install",self.notes,fail=True)
        self.modify(entry="Contents/main.el",dependencies=["missing.app"])
        self.cmd("install",self.notes,fail=True)
        self.modify(dependencies=[],platforms=["other"])
        self.cmd("install",self.notes,fail=True)
        self.cmd("install",self.notes/"Info.json",fail=True)
        self.assertFalse(self.cmd("discover")["apps"])

    def test_native_service_and_authorization(self):
        self.modify(runtime="native",entry="Contents/start",
                    services=[dict(name="worker",runtime="native",entry="Contents/service",
                                   recovery="on-failure",idempotent=True)])
        start=self.notes/"Contents/start"
        service=self.notes/"Contents/service"
        start.write_text('#!/bin/sh\necho "$1" > args\nsleep 1\n')
        service.write_text('#!/bin/sh\necho start >> calls\nexit 1\n')
        for f in (start,service):
            f.chmod(0o700)
        self.cmd("install",self.notes)
        row=self.cmd("prepare",self.key)
        support=Path(row["support"])
        self.assertFalse((support/"args").exists())
        self.cmd("run",self.key,"wrong",fail=True)
        with subprocess.Popen(self.tool+["run",self.key,row["digest"],"hello world"],env=self.env) as p:
            end=time.monotonic()+3
            while not (support/"args").exists() and time.monotonic()<end:
                time.sleep(.02)
            self.cmd("uninstall",self.key,fail=True)
            self.assertEqual(p.wait(timeout=5),0)
        self.assertEqual((support/"args").read_text().strip(),"hello world")
        self.assertGreaterEqual(len((support/"calls").read_text().splitlines()),2)
        self.assertEqual(self.cmd("status",self.key)["phase"],"completed")

    def test_heartbeat_and_shutdown(self):
        self.modify(runtime="native",entry="Contents/start",cpuSeconds=30,
                    services=[dict(name="silent",runtime="native",entry="Contents/stuck",
                                   heartbeatSeconds=1)])
        for file,command in (("start","exec sleep 12"),("stuck","exec sleep 10")):
            path=self.notes/"Contents"/file
            path.write_text("#!/bin/sh\n"+command+"\n")
            path.chmod(0o700)
        self.cmd("install",self.notes)
        row=self.cmd("prepare",self.key)
        with subprocess.Popen(self.tool+["run",self.key,row["digest"]],env=self.env) as p:
            try:
                log=self.root/"Logs"/(self.key+".jsonl")
                end=time.monotonic()+4
                while time.monotonic()<end:
                    if log.exists() and "heartbeat-timeout" in log.read_text():
                        break
                    time.sleep(.05)
                self.assertIn("heartbeat-timeout",log.read_text())
            finally:
                p.terminate()
                p.wait(timeout=3)
        self.assertEqual(self.cmd("status",self.key)["phase"],"cancelled")

    def test_kernel_audit(self):
        audit=self.root/"audit"
        env=dict(self.env,LISPM_RMR_AUDIT=str(audit),LISPM_AUDIT_MODE="sync",LISPM_AUDIT_KB="1")
        with subprocess.Popen([KERNEL],env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True) as p:
            self.assertIn(":rmr-v3",p.stdout.readline())
            for i in range(1,15):
                p.stdin.write(f'(submit {i} echo "private" :application "app.test" :workload :io)\n')
                p.stdin.flush()
                self.assertIn("success",p.stdout.readline())
            p.stdin.write("(submit 15 wait (:milliseconds 80))\n(submit 16 echo 1 :parent 15)\n")
            p.stdin.flush()
            for _ in range(2):
                self.assertIn("success",p.stdout.readline())
            p.communicate("(quit)\n",timeout=4)
        self.assertTrue((self.root/"audit.1").is_file())
        self.assertNotIn("private",audit.read_text())
        rows=reconstruct(audit)
        self.assertEqual(rows["skipped"],0)
        self.assertEqual(rows["tasks"][-1]["dependencies"],{"15":"SUCCESS"})

if __name__=="__main__":
    unittest.main(verbosity=2)
