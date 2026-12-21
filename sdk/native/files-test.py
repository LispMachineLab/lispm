# SPDX-License-Identifier: AGPL-3.0-or-later
"""Filesystem regression, including real Darwin file descriptors. No host writes."""
from pathlib import Path
import tempfile,sys,os
sys.path.insert(0,str(Path(__file__).resolve().parent))
with tempfile.TemporaryDirectory() as tmp:
    os.environ["LISPM_APP_HOME"]=str(Path(tmp)/"profile")
    from host import lapp
    from services import fs,snapshot,save_selected
    root=Path(tmp)/"Host Home"
    root.mkdir()
    lapp.ROOT.mkdir()
    def call(op,*args): return fs(root,op,list(args))
    def denied(op,*args):
        try: call(op,*args)
        except (ValueError,OSError): return
        raise AssertionError((op,args))
    for name in ("Desktop","Documents","Downloads","Library",".lispm","Other Files"):
        (root/name).mkdir()
    assert set(call("list","").splitlines())=={"Desktop/","Documents/","Downloads/","Other Files/"}
    key="Documents/สวัสดี world 🧪.txt"
    call("new",key)
    v="ไทย 🧪"
    save_selected(root,key,snapshot(root,key),v)
    assert call("preview",key)==v
    assert key.split("/")[1] in call("page","Documents","0")
    assert key in call("search","","world")
    call("duplicate",key)
    call("copy",key,"Downloads/file.txt")
    denied("copy",key,"Downloads/file.txt")
    denied("move",key,"Downloads/file.txt")
    call("rename","Downloads/file.txt","Desktop/moved")
    token=call("trash","Desktop/moved")
    assert not (root/"Desktop/moved").exists() and token in call("trash-items","")
    call("new","Desktop/moved")
    denied("restore",token)
    assert (root/"Desktop/moved").read_bytes()==b""
    (root/"Desktop/moved").unlink()
    call("restore",token)
    assert call("preview","Desktop/moved")==v
    print("PASS Home, Unicode, spaces, save, duplicate, copy, rename, recovery and collisions")
    for path in ("../profile","/tmp","Library",".lispm","Documents/../../","Documents//","Documents/\n"):
        denied("list",path)
    (root/"escape").symlink_to(lapp.ROOT)
    (root/"shortcut").symlink_to(root/key)
    (root/"dangling").symlink_to(root/"missing")
    for op in ("new","preview","trash","list","mkdir"):
        denied(op,"escape/file")
        denied(op,"dangling")
    denied("preview","shortcut")
    denied("move",key,"escape/target")
    denied("trash","Desktop")
    assert not list(lapp.ROOT.glob("target"))
    blocked=root/"Denied"
    blocked.mkdir(mode=0)
    try: denied("page","Denied","0")
    finally: blocked.chmod(0o700)
    print("PASS traversal, symlinks, protected paths and unreadable directory")
    for i in range(400): call("new",f"Other Files/Long item {i:04d}.txt")
    start="0"; entries=[]
    while True:
        start,*rows=call("page","Other Files",start).splitlines()
        entries.extend(rows)
        if start=="0": break
    assert len(set(entries))==len(entries)==400
    print("PASS pagination across 400 files")
