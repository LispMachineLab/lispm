"""Interactive disposable session only. Validate direct children before signals."""
import json, os, signal, subprocess, sys, time
from pathlib import Path

root=Path(sys.argv[1])
parent=int(sys.argv[2])
def call(method):
    output=subprocess.check_output([sys.executable,"-IB",str(Path(__file__).with_name("session_control.py")),
                                    str(root),method],timeout=5,text=True)
    print(output,flush=True)
    return json.loads(output)
def pid(role):
    row=call("status")["peers"][role]
    if row["exit"] is not None or not row["pid"]:
        return None
    target=int(row["pid"])
    if int(subprocess.check_output(["/bin/ps","-p",str(target),"-o","ppid="]))!=parent:
        raise RuntimeError("Not a direct disposable child")
    return target
def wait_new(role,old):
    for _ in range(30):
        current=pid(role)
        if current and current!=old:
            return current
        time.sleep(.5)
    raise RuntimeError("Missing replacement for "+role)
desktop=pid("desktop")
assert desktop and not pid("editor")
assert call("editor.open")["accepted"]
editor=wait_new("editor",None)
input("Wait for editor startup. Press Return to suspend the disposable editor for 60 s. ")
assert pid("editor")==editor
try:
    os.kill(editor,signal.SIGSTOP)
    start=time.monotonic()
    print("Exercise Finder file operations, menus, resize, focus, Stickies and Settings now.",flush=True)
    for _ in range(6):
        time.sleep(10)
        assert "T" in subprocess.check_output(["/bin/ps","-p",str(editor),"-o","state="],text=True)
        assert pid("desktop")==desktop
finally:
    os.kill(editor,signal.SIGCONT)
print("Resumed after",time.monotonic()-start)
input("Close the separate editor normally and press Return. ")
assert not pid("editor") and call("editor.open")["accepted"]
wait_new("editor",editor)
if input("Save all notes and close app windows. Type RECOVER to crash the disposable application host: ")=="RECOVER":
    host=pid("applications")
    assert host and host!=desktop
    os.kill(host,signal.SIGKILL)
    wait_new("applications",host)
    assert pid("desktop")==desktop
    input("Check for unwanted windows. Open Stickies again, edit/save and confirm persistence. Press Return. ")
else:
    print("NOT-RUN application host crash")
