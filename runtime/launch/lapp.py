#!/usr/bin/env python3
"""Local bundle operations. Discovery never imports bundle code."""
# SPDX-License-Identifier: AGPL-3.0-or-later
import argparse, contextlib, fcntl, hashlib, json, os, platform, re, shutil
import stat, subprocess, sys, tempfile, time, uuid
from pathlib import Path

ROOT = Path(os.environ.get("LISPM_APP_HOME", Path.home()/".lispm"/"user")).absolute()
APPS = ROOT/"Applications"
SUPPORT = ROOT/"Application Support"
CACHE = ROOT/"Caches"
TRASH = ROOT/"Trash"
LOGS = ROOT/"Logs"
INDEX = CACHE/"lapp-index.json"
TX = CACHE/"lapp-transaction.json"
ID = re.compile(r"[a-z][a-z0-9-]*(?:\.[a-z][a-z0-9-]*){1,7}")
KINDS = ("interactive","foreground","compute","io","agent","index","maintenance")
RUNTIMES = ("elisp","hybrid","native","sbcl")

def check(test, why):
    if not test:
        raise ValueError(why)

def ident(value):
    check(isinstance(value,str) and len(value)<=100 and ID.fullmatch(value), "invalid identifier")
    return value

def unique(pairs):
    check(len(pairs)==len(dict(pairs)), "duplicate JSON property")
    return dict(pairs)

def atomic(path, obj):
    fd,tmp = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd,"w") as fp:
            json.dump(obj,fp,sort_keys=True)
            fp.flush()
            os.fsync(fp.fileno())
        os.replace(tmp,path)
    finally:
        Path(tmp).unlink(missing_ok=True)

@contextlib.contextmanager
def locked():
    for directory in (ROOT,APPS,SUPPORT,ROOT/"Preferences",ROOT/"Frameworks",CACHE,LOGS,TRASH):
        directory.mkdir(parents=True,mode=0o700,exist_ok=True)
        check(not directory.is_symlink(), "unsafe application directory")
    with (CACHE/"lapp.lock").open("a") as fp:
        fcntl.flock(fp,fcntl.LOCK_EX)
        if TX.exists():
            recover()
        yield

def tree(path):
    check(path.is_dir() and not path.is_symlink(), "expected a real bundle directory")
    size = count = 0
    def fail(error):
        raise error
    for folder,dirs,files in os.walk(path,onerror=fail):
        for name in sorted(dirs+files):
            p=Path(folder)/name
            info=p.lstat()
            count+=1
            size+=info.st_size
            check(count<=4096 and size<=128*1024**2 and len(p.relative_to(path).parts)<=32,"bundle too large")
            check(stat.S_ISDIR(info.st_mode) or (stat.S_ISREG(info.st_mode) and info.st_nlink==1),
                  "links and special files are forbidden")
            check(not info.st_mode & 0o6000, "privileged mode")
            if name in files:
                yield p

def digest(path):
    h=hashlib.sha256()
    for p in sorted(tree(path)):
        h.update(os.fsencode(p.relative_to(path))+b"\0")
        h.update(str(p.stat().st_mode & 0o777).encode()+b"\0")
        with p.open("rb") as fp:
            content=hashlib.sha256()
            for block in iter(lambda:fp.read(65536),b""):
                content.update(block)
            h.update(content.digest())
    return h.hexdigest()

def tokens(value,limit=32):
    check(isinstance(value,list) and len(value)<=limit and
          all(isinstance(s,str) and re.fullmatch(r"[A-Za-z0-9.+_-]{1,100}",s) for s in value),
          "invalid manifest list")
    return value

def program(path,entry,runtime):
    check(runtime in RUNTIMES,"unknown runtime")
    check(isinstance(entry,str) and re.fullmatch(r"Contents/[\w./+-]+",entry)
          and ".." not in entry.split("/") and (path/entry).is_file(),"invalid entrypoint")
    if runtime in ("elisp","hybrid"):
        check(entry.endswith(".el"),"Elisp entry must end in .el")
    elif runtime=="native":
        check(os.access(path/entry,os.X_OK),"native entry is not executable")
    return str(path/entry)

def manifest(path,strict=True):
    check(path.is_dir() and not path.is_symlink(), "invalid bundle")
    info=path/"Info.json"
    check(info.is_file() and not info.is_symlink() and info.stat().st_size<=32768,"invalid Info.json")
    if strict:
        list(tree(path))
    d=json.loads(info.read_bytes(),object_pairs_hook=unique)
    check(isinstance(d,dict) and type(d.get("schema")) is int and d["schema"]==1,"unsupported schema")
    if strict and "integrity" in d:
        hashes=d["integrity"]
        check(isinstance(hashes,dict) and hashes=={
            str(p.relative_to(path)):hashlib.sha256(p.read_bytes()).hexdigest()
            for p in tree(path) if p!=info},"bundle integrity mismatch")
    key=ident(d.get("id"))
    name=d.get("name")
    check(isinstance(name,str) and name.strip() and name.isprintable() and len(name)<=64,"invalid name")
    check(isinstance(d.get("version"),str) and re.fullmatch(r"\d+\.\d+\.\d+",d["version"]),"invalid version")
    check(type(d.get("minSDK",1)) is int and d.get("minSDK",1)==1,"incompatible SDK")
    check(sys.platform in tokens(d.get("platforms",["darwin","linux"])),"incompatible OS")
    check(platform.machine() in tokens(d.get("architectures",[platform.machine()])),"incompatible CPU")
    deps=[ident(s) for s in tokens(d.get("dependencies",[]))]
    check(key not in deps,"self dependency")
    runtime=d.get("runtime")
    program(path,d.get("entry"),runtime)
    workload=d.get("workload","foreground")
    check(workload in KINDS,"invalid workload")
    cost=d.get("cost",1)
    check(type(cost) is int and 1<=cost<=16,"invalid cost")
    services=d.get("services",[])
    check(isinstance(services,list) and len(services)<=8,"invalid services")
    check(not services or runtime in ("native","sbcl"),"services require an independent runtime")
    names=set()
    for item in services:
        check(isinstance(item,dict) and item.get("runtime") in ("native","sbcl"),"invalid service")
        label=tokens([item.get("name")])[0]
        check(label not in names,"duplicate service")
        names.add(label)
        program(path,item.get("entry"),item["runtime"])
        if "heartbeatSeconds" in item:
            check(type(item["heartbeatSeconds"]) is int and 1<=item["heartbeatSeconds"]<=3600,
                  "invalid heartbeat interval")
        policy=item.get("recovery","never")
        check(policy=="never" or (policy=="on-failure" and item.get("idempotent") is True),
              "service retry requires idempotence")
    cpu=d.get("cpuSeconds")
    check(cpu is None or (runtime in ("native","sbcl") and type(cpu) is int and 1<=cpu<=86400),
          "invalid per-process CPU limit")
    check(d.get("recovery","never")=="never","main application replay is forbidden")
    return dict(id=key,name=name,version=d["version"],runtime=runtime,entry=d["entry"],
                dependencies=deps,workload=workload,cost=cost,services=sorted(names),
                capabilities=tokens(d.get("capabilities",[])),extensions=tokens(d.get("extensions",[])),
                path=str(path))

def scan():
    result={}
    errors=[]
    for path in sorted(APPS.glob("*.lapp")):
        if len(result)+len(errors)>=1024:
            raise ValueError("too many applications")
        try:
            row=manifest(path)
            check(row["id"] not in result,"duplicate identifier")
            result[row["id"]]=row
        except (OSError,ValueError,TypeError,RecursionError) as exc:
            errors.append([path.name,str(exc)[:240]])
    return result,errors

def resolve(index,key):
    visiting=set()
    seen=set()
    def visit(k):
        if k in seen:
            return
        check(k in index,"missing dependency or application "+k)
        check(k not in visiting and len(visiting)<64,"cyclic or too deep dependencies")
        visiting.add(k)
        row=index[k]
        if row["runtime"]=="sbcl":
            check(shutil.which("sbcl"),"SBCL unavailable")
        for child in row["dependencies"]:
            visit(child)
        visiting.remove(k)
        seen.add(k)
    visit(ident(key))
    return index[key]

def paths(tx):
    key=ident(tx["id"])
    check(re.fullmatch(r"[0-9a-f]{32}",tx["nonce"]),"invalid transaction")
    return APPS/(key+".lapp"), CACHE/("stage-"+tx["nonce"]), TRASH/(key+"-"+tx["nonce"]+".lapp")

def recover():
    tx=json.loads(TX.read_text())
    dest,stage,backup=paths(tx)
    if not dest.exists() and backup.exists():
        backup.rename(dest)
    if stage.exists():
        shutil.rmtree(stage)
    TX.unlink()

def idle(key):
    # Caller holds the registry lock, preventing a simultaneous supervised start.
    with (CACHE/(key+".guard")).open("a") as guard:
        try:
            fcntl.flock(guard,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("close the application first")

def change(op,arg,index):
    if op=="uninstall":
        d=resolve_path(index,arg)
        idle(arg)
        target=TRASH/(arg+"-"+uuid.uuid4().hex+".lapp")
        d.rename(target)
        return
    if op=="rollback":
        key=ident(arg)
        candidates=list(TRASH.glob(key+"-*.lapp"))
        check(candidates,"no previous version")
        source=max(candidates,key=lambda p:p.stat().st_ctime_ns)
    else:
        source=Path(arg).absolute()
        check(source.suffix==".lapp","only unpacked .lapp directories are accepted")
    row=manifest(source)
    key=row["id"]
    if op=="rollback":
        check(key==arg,"incorrect rollback ID")
    check(op!="install" or key not in index,"already installed")
    check(op!="update" or key in index,"not installed")
    tx=dict(id=key,nonce=uuid.uuid4().hex)
    dest,stage,backup=paths(tx)
    if key in index:
        idle(key)
        check(Path(index[key]["path"])==dest,"move manually installed bundle to its canonical ID first")
    check(not dest.is_symlink() and (not dest.exists() or key in index),"unmanaged destination")
    check(source.resolve() not in stage.parents and source.resolve()!=dest,"unsafe staging source")
    resolve(dict(index,**{key:row}),key)
    before=digest(source)
    atomic(TX,tx)
    try:
        shutil.copytree(source,stage,symlinks=True)
        check(digest(stage)==before and manifest(stage)["id"]==key,"staging verification failed")
        if dest.exists():
            dest.rename(backup)
        stage.rename(dest)
        TX.unlink()
    except BaseException:
        recover()
        raise

def resolve_path(index,key):
    check(ident(key) in index,"not installed")
    return Path(index[key]["path"])

def operation(op,arg):
    if op=="validate":
        return manifest(Path(arg).absolute())
    index,errors=scan()
    if op=="prepare":
        row=resolve(index,arg)
        support=SUPPORT/arg
        support.mkdir(mode=0o700,exist_ok=True)
        check(not support.is_symlink(),"unsafe support directory")
        return dict(row,digest=digest(Path(row["path"])),support=str(support))
    if op not in ("discover","repair"):
        change(op,arg,index)
        index,errors=scan()
    result=dict(apps=list(index.values()),errors=errors)
    atomic(INDEX,result)
    return result


def run(key,expected,arguments):
    sys.dont_write_bytecode=True
    sys.path.insert(0,str(Path(__file__).resolve().parent))
    import supervisor
    with locked():
        row=operation("prepare",key)
        check(row["digest"]==expected,"bundle changed after authorization")
        path=Path(row["path"])
        data=json.loads((path/"Info.json").read_bytes())
        def command(item):
            runtime=item["runtime"]
            entry=program(path,item["entry"],runtime)
            check(runtime in ("native","sbcl"),"use the desktop for Elisp")
            if runtime=="sbcl":
                sbcl=shutil.which("sbcl")
                check(sbcl,"SBCL unavailable")
                return [sbcl,"--noinform","--no-sysinit","--no-userinit","--script",entry]
            return [entry]
        commands={"main":(command(data)+arguments,False)}
        for item in data.get("services",[]):
            commands["service."+item["name"]]=(command(item),item.get("recovery")=="on-failure")
        receipt=uuid.uuid4().hex
        heartbeats={"service."+item["name"]:(CACHE/(receipt+"."+item["name"]),item["heartbeatSeconds"])
                    for item in data.get("services",[]) if "heartbeatSeconds" in item}
        journal=LOGS/(key+".jsonl")
        checkpoint=CACHE/(key+".instance")
        guard=(CACHE/(key+".guard")).open("a")
        fcntl.flock(guard,fcntl.LOCK_EX|fcntl.LOCK_NB)
        state=dict(id=key,receipt=receipt,digest=expected,dependencies=row["dependencies"],
                   phase="starting",children={})
        if checkpoint.exists():
            prior=json.loads(checkpoint.read_text())
            if prior["phase"] not in ("completed","failed","cancelled","ambiguous"):
                supervisor.event(journal,receipt=prior["receipt"],state="ambiguous")
        atomic(checkpoint,state)
    def record(name,status,pid,code):
        state["children"][name]=dict(status=status,pid=pid,code=code)
        state["phase"]="running"
        atomic(checkpoint,state)
        supervisor.event(journal,receipt=receipt,child=name,state=status,pid=pid,code=code)
    if data.get("cpuSeconds"):
        import resource
        current,hard=resource.getrlimit(resource.RLIMIT_CPU)
        limit=data["cpuSeconds"]
        for existing in (current,hard):
            if existing!=resource.RLIM_INFINITY:
                limit=min(existing,limit)
        resource.setrlimit(resource.RLIMIT_CPU,(limit,limit))
    if row["workload"] in ("index","maintenance"):
        os.nice(5)
    env=dict(os.environ,LISPM_IV_ROOT=str(Path(__file__).resolve().parents[2]),LISPM_APPLICATION_ID=key,LISPM_APPLICATION_SUPPORT=row["support"],
             LISPM_RECEIPT=receipt,LISPM_BUNDLE=str(path))
    try:
        code=supervisor.manage(commands,record,parent=True,env=env,cwd=row["support"],heartbeats=heartbeats,
                               main_stdin=arguments==["--sdk-stdio"] and row["runtime"]=="sbcl")
        state["phase"]="completed" if code==0 else ("cancelled" if code==143 else "failed")
        return code
    except BaseException:
        state["phase"]="ambiguous"
        raise
    finally:
        atomic(checkpoint,state)
        supervisor.event(journal,receipt=receipt,state=state["phase"])
        guard.close()
        for path,_ in heartbeats.values():
            path.unlink(missing_ok=True)

def main():
    os.umask(0o077)
    parser=argparse.ArgumentParser()
    parser.add_argument("op",choices=("discover","repair","install","validate","update","uninstall",
                                      "rollback","prepare","run","status"))
    parser.add_argument("target",nargs="?")
    parser.add_argument("rest",nargs=argparse.REMAINDER)
    a=parser.parse_args()
    if a.op=="run":
        check(a.rest,"explicit authorized digest required")
        return run(ident(a.target),a.rest[0],a.rest[1:])
    with locked():
        if a.op=="status":
            key=ident(a.target)
            result=json.loads((CACHE/(key+".instance")).read_text())
            if result["phase"] in ("starting","running"):
                with (CACHE/(key+".guard")).open("a") as fp:
                    try:
                        fcntl.flock(fp,fcntl.LOCK_EX|fcntl.LOCK_NB)
                        result["phase"]="ambiguous"
                    except BlockingIOError:
                        pass
        else:
            result=operation(a.op,a.target)
        print(json.dumps(result))
    return 0

if __name__=="__main__":
    try:
        sys.exit(main())
    except (OSError,ValueError,TypeError,KeyError,RecursionError) as exc:
        print(json.dumps(dict(error=type(exc).__name__,message=str(exc)[:500])),flush=True)
        sys.exit(1)
