# SPDX-License-Identifier: AGPL-3.0-or-later
"""Manager-authorized services. No caller-controlled executable or directory root."""
import asyncio as a
import stat, hashlib
from contextlib import contextmanager
import json, os, platform, shutil, subprocess, time, uuid
from pathlib import Path
from collections import deque
import lapp
from backend import Backend
from client import IPCError

NAMES = ("Finder","ApplicationManager","ControlPanels","TaskManager","SystemInformation",
         "SystemConsole","TextEdit","Calculator","Stickies","Clock","CharacterMap","HelpViewer")
IDS = {"org.lispm."+name.lower():name for name in NAMES}
POLICY = {
    "Finder": {"files"}, "ApplicationManager":{"packages","tasks"},
    "ControlPanels":{"settings","info"}, "TaskManager":{"tasks"},
    "SystemInformation":{"info"}, "SystemConsole":{"logs"}, "TextEdit":{"documents"},
    "Calculator":set(), "Stickies":{"data","timer"}, "Clock":{"timer"},
    "CharacterMap":set(), "HelpViewer":{"help"},
}
COMMON={"data","clipboard"}
def registry():
    p=lapp.CACHE/"gen1-trust.json"
    if not p.is_file() or p.is_symlink(): return {}
    return json.loads(p.read_text())

def grant(row):
    # Registry installed by an explicit manager action from selected release bundles.
    # App manifest is only a restriction. Digest change requires reauthorization.
    name=IDS.get(row["id"])
    if not name or registry().get(row["id"])!=row["digest"]: return set()
    return (POLICY[name]|COMMON)&set(row["capabilities"])

def safe(root,key,*,empty=False):
    root=Path(root)
    p=Path(key)
    if p.is_absolute() or ".." in p.parts or (not empty and not p.parts):
        raise ValueError("path outside authorized directory")
    current=root
    if root.is_symlink(): raise ValueError("unsafe root")
    for part in p.parts:
        current=current/part
        if current.is_symlink(): raise ValueError("symbolic link denied")
    return current

def text_file(path):
    if not path.is_file() or path.stat().st_size>16384: raise ValueError("expected bounded text file")
    text=path.read_text(encoding="utf-8")
    if len(text)>4096: raise ValueError("document exceeds preview limit")
    return text

def write_text(path,text):
    if len(text)>4096 or not path.parent.is_dir(): raise ValueError("text/parent limit")
    tmp=path.parent/(".tmp-"+uuid.uuid4().hex)
    try:
        with tmp.open("x",encoding="utf-8") as fp:
            fp.write(text); fp.flush(); os.fsync(fp.fileno())
        os.replace(tmp,path)
    finally: tmp.unlink(missing_ok=True)

def listing(path,query=""):
    return "\n".join(f"{p.name}{'/' if p.is_dir() else ''}" for p in sorted(path.iterdir(),key=lambda p:p.name.casefold())[:100]
                     if query.casefold() in p.name.casefold() and not p.is_symlink() and "\n" not in p.name)[:4096]

def bounded_lines(lines):
    # Never turn a truncated filename into the name of another item.
    used=0
    result=[]
    for line in lines:
        if used+len(line)+1>4096: break
        result.append(line)
        used+=len(line)+1
    return "\n".join(result)

def parts(key):
    if not isinstance(key,str) or key.startswith("/") or any(c in key for c in "\r\n\0"):
        raise ValueError("Use a Home-relative path")
    segments=key.split("/") if key else []
    if any(not s or s.startswith(".") for s in segments):
        raise PermissionError("Hidden and relative path components are protected")
    if segments and segments[0].casefold()=="library":
        raise PermissionError("Home Library is protected")
    return segments

def directory(fd,name):
    return os.open(name,os.O_DIRECTORY|os.O_RDONLY|os.O_NOFOLLOW,dir_fd=fd)

@contextmanager
def at(root,key,*,folder=False):
    # Pin every parent. Never re-open a validated parent via a caller path.
    names=parts(key)
    if not names and not folder: raise ValueError("Select an item")
    fd=directory(None,root)
    try:
        for name in (names if folder else names[:-1]):
            child=directory(fd,name)
            os.close(fd)
            fd=child
        yield fd,None if folder else names[-1]
    finally: os.close(fd)

def stat_item(fd,name):
    st=os.stat(name,dir_fd=fd,follow_symlinks=False)
    if stat.S_ISLNK(st.st_mode): raise PermissionError("Symbolic links are protected")
    return st

def file_reader(fd,name):
    st=stat_item(fd,name)
    if not stat.S_ISREG(st.st_mode) or st.st_nlink!=1:
        raise PermissionError("Only regular, unlinked files are supported")
    handle=os.open(name,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK,dir_fd=fd)
    if not os.path.samestat(st,os.fstat(handle)):
        os.close(handle)
        raise ValueError("File changed. Refresh Finder.")
    return os.fdopen(handle,"rb")

def snapshot(root,key):
    with at(root,key) as (fd,name), file_reader(fd,name) as f:
        st=os.fstat(f.fileno())
        data=f.read(16385)
        if len(data)>16384 or b"\x00" in data: raise ValueError("Expected a small UTF-8 document")
        text=data.decode("utf-8")
        if len(text)>4096: raise ValueError("Document exceeds 4096 characters")
        return text,(st.st_dev,st.st_ino,st.st_mtime_ns,st.st_ctime_ns)

def save_selected(root,key,previous,text):
    if len(text)>4096: raise ValueError("Document limit")
    with at(root,key) as (fd,name):
        # Keep host permissions, xattrs and ACLs. Refuse writes when the
        # file itself is read-only even if the directory permits replacement.
        with file_reader(fd,name) as src:
            st=os.fstat(src.fileno())
            if not stat.S_IMODE(st.st_mode)&0o222: raise PermissionError("Read-only document")
            if snapshot(root,key)!=previous: raise ValueError("File changed on disk")
            out=os.open(name,os.O_WRONLY|os.O_NOFOLLOW|os.O_NONBLOCK,dir_fd=fd)
            with os.fdopen(out,"wb") as f:
                if not os.path.samestat(st,os.fstat(out)) or snapshot(root,key)!=previous:
                    raise ValueError("File changed on disk")
                data=text.encode("utf-8")
                f.write(data); f.flush(); f.truncate(); os.fsync(out)
    return snapshot(root,key)

def move_exclusive(src,name,dst,target):
    # macOS RENAME_EXCL prevents a race with a newly created destination.
    import ctypes
    rename=ctypes.CDLL(None,use_errno=True).renameatx_np
    if rename(src,os.fsencode(name),dst,os.fsencode(target),4):
        err=ctypes.get_errno()
        raise OSError(err,os.strerror(err),target)

def visible_entries(fd,home):
    rows=[]
    for n in os.listdir(fd):
        if n.startswith(".") or (home and n.casefold()=="library"): continue
        if any(c in n for c in "\r\n") or os.fsdecode(os.fsencode(n))!=n: continue
        try:
            n.encode()
            mode=os.stat(n,dir_fd=fd,follow_symlinks=False).st_mode
        except (FileNotFoundError,UnicodeError): continue
        if stat.S_ISDIR(mode): rows.append(n+"/")
        elif stat.S_ISREG(mode) or stat.S_ISLNK(mode): rows.append(n)
    return sorted(rows,key=lambda n:(not n.endswith("/"),n.casefold()))

def page(rows,offset):
    if offset<0: raise ValueError("Invalid offset")
    result=[]; size=0
    for row in rows[offset:]:
        if size+len(row)+1>4050: break
        result.append(row); size+=len(row)+1
    end=offset+len(result)
    return str(end if end<len(rows) else 0)+"\n"+"\n".join(result)

def fs(root,op,args):
    key=args[0] if args else ""
    trash=lapp.ROOT/"Finder Trash"
    if op in ("trash-items","trash-list","restore","trash"):
        trash.mkdir(mode=0o700,exist_ok=True)
        if trash.is_symlink() or trash.stat().st_uid!=os.getuid() or trash.stat().st_mode&0o077:
            raise PermissionError("Unsafe recovery directory")
    if op in ("trash-items","trash-list","restore"):
        def origin(token):
            if len(token)!=32 or any(c not in "0123456789abcdef" for c in token):
                raise ValueError("Invalid recovery token")
            slot=safe(trash,token)
            meta=json.loads(safe(slot,"origin.json").read_text())
            if meta["root"]!=str(root): raise PermissionError("Different Home")
            parts(meta["path"])
            return slot,meta["path"]
        if op=="restore":
            slot,dest=origin(key)
            with at(root,dest) as (fd,n), at(slot,"item") as (src,item):
                stat_item(src,item)
                move_exclusive(src,item,fd,n)
            (slot/"origin.json").unlink(); slot.rmdir()
            return "Restored"
        rows=[]
        for slot in trash.iterdir():
            try:
                _,dest=origin(slot.name)
                if (slot/"item").exists(): rows.append(slot.name+" "+dest)
            except (ValueError,KeyError,FileNotFoundError): continue
        return bounded_lines(sorted(rows))
    if op in ("list","page","search"):
        with at(root,key,folder=True) as (fd,_):
            rows=visible_entries(fd,not key)
        if op=="list": return bounded_lines(rows)
        if op=="page": return page(rows,int(args[1]))
        found=[]; todo=[key]; scanned=0; skipped=0
        while todo and scanned<10000 and len(found)<80:
            folder=todo.pop()
            try:
                with at(root,folder,folder=True) as (fd,_): entries=visible_entries(fd,not folder)
            except OSError:
                skipped+=1; continue
            for entry in entries:
                scanned+=1
                child=(folder+"/" if folder else "")+entry.rstrip("/")
                if entry.endswith("/"): todo.append(child)
                if args[1].casefold() in entry.casefold(): found.append(child)
                if scanned>=10000 or len(found)>=80: break
        if skipped: found.insert(0,f"[Skipped {skipped} inaccessible folders]")
        if todo or scanned>=10000 or len(found)>=80: found.insert(0,"[Search limit reached]")
        return bounded_lines(found)
    if op=="preview": return snapshot(root,key)[0]
    with at(root,key) as (fd,n):
        if op=="mkdir": os.mkdir(n,0o700,dir_fd=fd); return "Folder created"
        if op=="new":
            os.close(os.open(n,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600,dir_fd=fd))
            return "File created"
        st=stat_item(fd,n)
        if op=="info": return f"{n} | {st.st_size} bytes | {time.ctime(st.st_mtime)}"
        if op=="trash":
            if len(parts(key))==1 and stat.S_ISDIR(st.st_mode):
                raise PermissionError("Home folders are protected")
            token=uuid.uuid4().hex; slot=trash/token; slot.mkdir(mode=0o700)
            lapp.atomic(slot/"origin.json",dict(root=str(root),path=key))
            with at(slot,"item") as (dst,target): move_exclusive(fd,n,dst,target)
            return token
        if op not in ("move","rename","copy","duplicate"): raise ValueError("Unknown file command")
        if not stat.S_ISREG(st.st_mode) or st.st_size>16*1024*1024: raise ValueError("Regular files up to 16 MiB")
        if op=="duplicate":
            p=Path(key)
            for i in range(1,1001):
                dest=p.with_name(p.stem+" copy"+(f" {i}" if i>1 else "")+p.suffix)
                try: os.stat(dest.name,dir_fd=fd,follow_symlinks=False)
                except FileNotFoundError: break
            target=str(dest)
        else: target=args[1]
        with at(root,target) as (dst,t):
            if op in ("move","rename"): move_exclusive(fd,n,dst,t)
            else:
                temp=".lispm-copy-"+uuid.uuid4().hex
                with file_reader(fd,n) as src:
                    out=os.open(temp,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600,dir_fd=dst)
                    try:
                        with os.fdopen(out,"wb") as output:
                            shutil.copyfileobj(src,output,65536)
                            output.flush(); os.fsync(out)
                        move_exclusive(dst,temp,dst,t)
                    finally:
                        try: os.unlink(temp,dir_fd=dst)
                        except FileNotFoundError: pass
        return "Done"

class Services:
    def __init__(self,owner):
        self.owner=owner
        self.docs={}
        self.selected_files={}
        self.lock=a.Lock()
    async def close(self):
        await a.gather(*(x[0].close() for x in self.docs.values()),return_exceptions=True)
        self.docs.clear()
    async def document(self,op,args):
        base=Path(self.owner.row["support"])
        name=args[0]
        shared=name.startswith("Home/")
        if shared:
            if name not in self.selected_files: raise PermissionError("Open this file in Finder first")
            root=self.owner.c.document_root
            key=name[len("Home/"):]

            if op in ("open","save") and snapshot(root,key)!=self.selected_files[name]:
                raise ValueError("File changed on disk. Save a copy instead.")
        else: path=safe(base,name)
        if op=="open":
            if args[0] in self.docs: return await self.document("read",args)
            if len(self.docs)>=4: raise ValueError("four document limit")
            if shared:
                path=base/(".selected-"+hashlib.sha256(name.encode()).hexdigest()+".txt")
                write_text(path,self.selected_files[name][0])
            if not path.exists():
                with path.open("x"): pass
            text_file(path)
            backend=Backend(self.owner.c.svc.hub,"org.lispm.esl."+uuid.uuid4().hex)
            identity=await backend.start(base,path)
            self.docs[args[0]]=[backend,identity,None,0]
            return await self.document("read",args)
        backend,identity,rev,n=self.docs[args[0]]
        if op=="close":
            # Backend checkpoint is retained. Closing unsaved documents explicitly is a caller action.
            await backend.close(); del self.docs[args[0]]; return "Closed"
        async def call(kind,params):
            nonlocal rev,n
            reply=await self.owner.c.svc.control.call(backend.service,"document.edit",
                dict(identity,version=1,revision=rev,operation=kind,args=params,request=uuid.uuid4().hex),timeout_ms=2000)
            if "error" in reply: raise ValueError(reply["error"])
            rev=reply["state"]["revision"]; n=reply["state"]["length"]
            self.docs[args[0]][2:]=[rev,n]
            return reply
        if rev is None: await call("info",[])
        if op=="replace":
            await call("replace",[0,n,args[1]])
        elif op=="save":
            # Replace and save are distinct; failed save retains recovery checkpoint.
            await call("replace",[0,n,args[1]])
            if shared:
                # Retain the original bytes before updating an existing host file.
                write_text(base/(".before-"+hashlib.sha256(name.encode()).hexdigest()), self.selected_files[name][0])
            await call("save",[])
            if shared:
                # Preserve ESL's original encoding and line-ending decisions.
                shadow=base/(".selected-"+hashlib.sha256(name.encode()).hexdigest()+".txt")
                content=shadow.read_bytes().decode("utf-8")
                self.selected_files[name]=save_selected(root,key,self.selected_files[name],content)
        elif op in ("undo","redo"): await call(op,[])
        elif op=="find": return str((await call("find",[args[1]]))["value"])
        elif op=="save-as":
            dest=safe(base,args[1])
            with dest.open("x",encoding="utf-8") as f: f.write((await call("read",[0,min(n,4096)]))["value"])
            return "Saved copy"
        elif op!="read": raise ValueError("unknown document operation")
        return (await call("read",[0,min(n,4096)]))["value"]

    async def invoke(self,method,args):
        group,op=method.split(".",1)
        o=self.owner; c=o.c
        if group not in o.grants: raise PermissionError("capability required")
        if len(args)>8 or any(len(arg)>4096 for arg in args): raise ValueError("argument limit")
        base=Path(o.row["support"])
        if group=="data":
            p=safe(base,args[0] if args else "",empty=op=="list")
            if op=="list": return listing(p)
            if op=="read": return text_file(p)
            if op=="create":
                with p.open("x",encoding="utf-8") as f: f.write(args[1])
                return "Created"
            if op=="write": write_text(p,args[1]); return "Saved"
            if op=="delete":
                # Preserve recoverable content under a unique name.
                p.rename(base/(".deleted-"+uuid.uuid4().hex)); return "Moved to recovery"
        if group=="files":
            root=c.document_root
            if op=="edit":
                name="Home/"+args[0]
                if len(name)>512: raise ValueError("Document path too long")
                selected=await a.to_thread(snapshot,root,args[0])
                key="org.lispm.textedit"
                await c.launch_essential(list(IDS).index(key))
                for _ in range(100):
                    entry=c.running.get(key)
                    if not entry: raise ValueError("TextEdit unavailable")
                    editor=entry[0]
                    if editor.windows: break
                    await a.sleep(.03)
                else: raise ValueError("TextEdit launch timeout")
                if "documents" not in editor.grants: raise PermissionError("TextEdit not authorized")
                svc=editor.services
                if name not in svc.docs:
                    if len(svc.selected_files)>=16 and name not in svc.selected_files:
                        raise ValueError("Restart TextEdit to open more files")
                    svc.selected_files[name]=selected
                async with c.surface_lock:
                    await editor.configure("!window-op 1 restore 0 0")
                    await editor.configure("!window-op 1 focus 0 0")
                editor.enqueue("open-file "+name.encode().hex())
                return "Open requested in TextEdit"
            async with self.lock:
                try: return await a.to_thread(fs,root,op,args)
                except PermissionError as exc:
                    if exc.errno in (1,13):
                        raise PermissionError("Access denied by macOS. Check Files and Folders permissions.") from exc
                    raise
        if group=="clipboard":
            if op=="copy":
                p=await a.create_subprocess_exec("/usr/bin/pbcopy",stdin=-1,env=dict(os.environ,LC_ALL="en_US.UTF-8"))
                try:
                    await a.wait_for(p.communicate(args[0].encode()),3)
                finally:
                    if p.returncode is None:
                        p.kill()
                        await p.wait()
                if p.returncode: raise OSError("clipboard")
                return "Copied"
            if op=="paste":
                p=await a.create_subprocess_exec("/usr/bin/pbpaste",stdout=-1,env=dict(os.environ,LC_ALL="en_US.UTF-8"))
                try:
                    try:
                        data=await a.wait_for(p.stdout.readexactly(16385),3)
                    except a.IncompleteReadError as exc:
                        data=exc.partial
                    if len(data)>16384: raise ValueError("clipboard limit")
                    await a.wait_for(p.wait(),2)
                    if p.returncode: raise OSError("clipboard")
                    text=data.decode("utf-8")
                    if len(text)>4096: raise ValueError("Clipboard exceeds editor limit")
                    return text
                finally:
                    if p.returncode is None:
                        p.kill()
                        await p.communicate()
        if group=="documents":
            async with self.lock: return await self.document(op,args)
        if group=="packages":
            if op=="launch": await c.launch_app(lapp.ident(args[0])); return "Launch requested"
            if op=="terminate": c.terminate_app(lapp.ident(args[0])); return "Close requested"
            with lapp.locked():
                if op=="list":
                    return "\n".join(f"{r['id']} | {r['version']} | {'running' if r['id'] in c.running else 'idle'}" for r in lapp.scan()[0].values())[:4096]
                if op=="details":
                    r=lapp.operation("prepare",lapp.ident(args[0]))
                    return json.dumps({k:v for k,v in r.items() if k not in ("path","support")},indent=1)[:4096]
                if op in ("install","update"):
                    # User-selected incoming directory only; manager grants remain unchanged.
                    p=safe(lapp.ROOT/"Incoming",args[0]); lapp.operation(op,str(p)); return "Done"
                if op in ("uninstall","rollback"):
                    lapp.operation(op,lapp.ident(args[0])); return "Done"
        if group=="tasks":
            if op=="list":
                lines=[f"{key} running" for key in c.running]
                for entry in c.svc.hub.broker.pending.values():
                    if entry.kind=="managed":
                        t=entry.params
                        lines.append(f"{t['task']} {entry.conn.identity[0]} {t['state']} {t['job']} p={t['priority']} cost={t['cost']}")
                return "\n".join(lines)[:4096]
            if op=="cancel":
                for entry in list(c.svc.hub.broker.pending.values()):
                    if entry.kind=="managed" and entry.params["task"]==args[0]:
                        if not c.svc.hub.broker.write("(cancel %d)"%entry.uid): raise RuntimeError("kernel offline")
                        return "Cancel requested"
                raise ValueError("unknown task")
            if op=="terminate": c.terminate_app(lapp.ident(args[0])); return "Close requested"
        if group=="info":
            if op!="read": raise ValueError("info method")
            disk=shutil.disk_usage(lapp.ROOT)
            async def sysctl(key):
                p=await a.create_subprocess_exec("/usr/sbin/sysctl","-n",key,stdout=-1,stderr=-3)
                data,_=await a.wait_for(p.communicate(),2); return data.decode().strip() if not p.returncode else "Unavailable"
            sb=await a.create_subprocess_exec("sbcl","--version",stdout=-1)
            version=(await sb.communicate())[0].decode().strip()
            rev=Path(__file__).resolve().parents[2]/"REVISION"
            return "\n".join([platform.platform(),await sysctl("hw.model"),platform.machine(),
               "Memory bytes "+await sysctl("hw.memsize"),f"Storage free {disk.free}",version,
               "RMR IV | SDK 1.0 preview | LSI 1 | IPC 1",("Revision "+rev.read_text().strip()) if rev.exists() else "Source checkout",
               "LDS "+("online" if "org.lispm.lds" in c.svc.hub.broker.services else "offline"),"ESL "+str(Backend.capabilities()["available"])])
        if group=="logs":
            if op=="read":
                return "\n".join(c.diagnostics)[-4096:]
        if group=="settings":
            p=lapp.ROOT/"Preferences"/"gen1.json"
            if op=="desktop":
                return " ".join([c.prefs["background"],str(int(c.prefs["remember"])),str(int(c.prefs["shade"])),str(c.prefs["revision"])])
            if op=="appearance":
                background,remember,shade,revision=args
                if background not in ("Iris","Slate","Pine") or {remember,shade}-{"0","1"}:
                    raise ValueError("Invalid preferences")
                if int(revision)!=c.prefs["revision"]: raise ValueError("Reload settings before applying")
                prefs=dict(background=background,remember=remember=="1",shade=shade=="1",revision=int(revision)+1)
                lapp.atomic(p.parent/"desktop-v1.json",prefs)
                c.prefs=prefs
                return "Applied"
            if op=="credits": return str(json.loads(p.read_text()).get("LISPM_APP_CREDITS",32)) if p.exists() else "32"
            if op=="read": return p.read_text() if p.exists() else "{}"
            if op=="save":
                values=json.loads(args[0])
                allowed={"LISPM_APP_CREDITS":(1,256),"LISPM_RMR_WORKERS":(1,64)}
                # Only the actually supported app credit setting is applied next launch.
                if set(values)-{"LISPM_APP_CREDITS"}: raise ValueError("unsupported setting")
                if any(type(v)!=int or not 32<=v<=256 for v in values.values()): raise ValueError("credit range 32..256")
                lapp.atomic(p,values); return "Saved; next session"
            if op=="defaults": lapp.atomic(p,{}); return "Defaults next session"
        if group=="help" and op=="read":
            p=Path(__file__).with_name("USER-GUIDE.md")
            data=p.read_text()
            page=int(args[0]); return data[page*1800:(page+1)*1800]
        raise ValueError("unsupported operation")
