# SPDX-License-Identifier: AGPL-3.0-or-later
"""Keep service, synthetic and physical results separate."""
import argparse,json,os,platform,shutil,subprocess,sys,tempfile
from pathlib import Path

here=Path(__file__).resolve().parent
root=here.parents[2]
durations={"90s":90,"1h":3600,"6h":21600,"24h":86400}
parser=argparse.ArgumentParser()
parser.add_argument("--soak",choices=durations)
parser.add_argument("--gui",action="store_true")
args=parser.parse_args()
folder=Path(tempfile.mkdtemp(prefix="LispM-validation-",dir=Path.home()))
print(folder,flush=True)
revision=(root/"REVISION").read_text().strip() if (root/"REVISION").exists() else subprocess.check_output(["git","rev-parse","HEAD"],cwd=root,text=True).strip()
(folder/"REVISION").write_text(revision+"\n")
results={}
def record(name,status):
    results[name]=status
    print(name,status,flush=True)
    temp=folder/"report.tmp"
    temp.write_text(json.dumps(results,indent=2))
    temp.replace(folder/"report.json")
    (folder/"summary.txt").write_text("".join(f"{k}  {v}\n" for k,v in results.items()))

def test(name,*cmd,timeout=120):
    record(name,"UNVERIFIED")
    try:
        with (folder/(name+".log")).open("wb") as f:
            rc=subprocess.run(cmd,cwd=here,env=env,stdout=f,stderr=subprocess.STDOUT,timeout=timeout).returncode
        data=(folder/(name+".log")).read_text(errors="replace")
        status="PASS" if rc==0 else "FAIL"
        if name=="service" and seconds:
            rows=[json.loads(line) for line in data.splitlines() if line.startswith("{")]
            samples=[r for r in rows if "footprint_bytes" in r]
            finished=[r for r in rows if r.get("seconds",0)>=seconds and "processes" not in r and r.get("jobs",0)>0]
            if not finished or "PASS owner recovery" not in data: status="FAIL"
            if not samples or "ENVIRONMENT-BLOCKED" in data: record("resource-sampling","ENVIRONMENT-BLOCKED")
            else:
                record("resource-sampling","PASS")
                summary={key:dict(first=values[0],last=values[-1],maximum=max(values))
                    for key in ("process_count","footprint_bytes","rss_kib","fd_count","pending","stable_cpu_percent")
                    if (values:=[r[key] for r in samples if r.get(key) is not None])}
                (folder/"resources.json").write_text(json.dumps(summary,indent=2))
                if not any(r.get("survivors")==[] for r in rows): status="FAIL"
        if rc==7 and name in ("desktop","input","clipboard","physical-windows"): status="ENVIRONMENT-BLOCKED"
        if rc and name=="filesystem" and "PermissionError" in data: status="ENVIRONMENT-BLOCKED"
    except PermissionError as e:
        (folder/(name+".log")).write_text(str(e))
        status="ENVIRONMENT-BLOCKED"
    except (OSError,subprocess.TimeoutExpired) as e:
        print(e)
        status="FAIL"
    record(name,status)

if platform.system()!="Darwin" or platform.machine()!="arm64" or not shutil.which("sbcl") or sys.version_info<(3,9):
    record("preflight","ENVIRONMENT-BLOCKED")
    sys.exit(2)
record("preflight","PASS")
py=[sys.executable,"-IB"]
with tempfile.TemporaryDirectory() as home:
    env=dict(os.environ,HOME=home)
    env.pop("LDS_TEST",None)
    test("filesystem",*py,"-c","""import socket,tempfile,os
with tempfile.TemporaryDirectory(dir='/tmp') as d:
    path=d+'/listener'
    with socket.socket(socket.AF_UNIX) as server:
        server.bind(path)
        os.chmod(path,0o600)
        server.listen(1)
        for i in range(2):
            with socket.socket(socket.AF_UNIX) as client:
                client.connect(path)
                with server.accept()[0] as peer:
                    peer.sendall(b'ok')
                    assert client.recv(2)==b'ok'
    os.unlink(path)
    assert not os.path.exists(path)""")
    test("enumeration",*py,"-c","import sys;sys.path.insert(0,'.');from session_usage import sample;print(sample())")
    test("offscreen-windows",*py,"windows-test.py")
    seconds=durations.get(args.soak,0)
    test("service",*py,"endurance.py",str(seconds),timeout=seconds+90)
    test("independent-client",*py,"integration.py")
    test("synthetic",*py,"test_transport.py")
    if shutil.which("emacs"):
        test("esl",*py,"esl-test.py")
        test("composition",*py,"input-test.py","--check")
        test("clipboard",*py,"input-test.py","--clipboard")
    else: record("esl","NOT-RUN")
    if args.gui:
        print("Exercise desktop menus, resize, drag, switch workspace and shut down. Then test Thai input and clipboard in the optional probe. Close it to finish.",flush=True)
        bundle=root/"LispM.app/Contents/MacOS/LispM"
        if bundle.exists():
            test("desktop",str(bundle),timeout=None)
            data=(folder/"desktop.log").read_text(errors="replace")
            record("bundle-identity","PASS" if "presenter=LispM bundle=org.lispm.foundation.review" in data else "FAIL")
        else: test("desktop",*py,"desktop_runtime.py",timeout=None)
        if results.get("desktop")=="PASS":
            print("Next, click the center control in alpha and beta. Resize, minimize, restore and close both before Special > Shut Down.",flush=True)
            test("physical-windows",*py,"windows-test.py","--gui",timeout=None)
        else: record("physical-windows",results["desktop"])
        if shutil.which("emacs"): test("input",*py,"input-test.py",timeout=None)
    else: record("desktop","NOT-RUN")
    checks=["LispM identity in Dock and menu bar, desktop visible",
            "Strip collapse and clock, Special menu drag and arrow keys",
            "Move, resize, change screen, open and dismiss About",
            "Switch workspace and verify independent icon placement",
            "Thai, dead keys, composition, candidate position, drag selection and clipboard",
            "Shut Down, no orphaned session processes"]
    (folder/"physical.txt").write_text("\n".join("[ ] "+item for item in checks))
    if args.gui and results.get("desktop")=="PASS" and sys.stdin.isatty():
        for item in checks:
            ans=input(item+" [y/n/skip] ").strip().lower()
            record("manual "+item,{"y":"PASS","n":"FAIL"}.get(ans,"UNVERIFIED"))
    else: record("physical-interaction","UNVERIFIED")
    if seconds:
        record(args.soak,results["service"])
    if seconds!=86400: record("24h","NOT-RUN")
    record("architecture-review","UNVERIFIED")
sys.exit(1 if "FAIL" in results.values() else 2 if "ENVIRONMENT-BLOCKED" in results.values() else 3)
