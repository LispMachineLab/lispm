#!/usr/bin/env python3
"""Process-group supervisor, also usable without Emacs for a private socket kernel."""
# SPDX-License-Identifier: AGPL-3.0-or-later
import select, argparse, collections, contextlib, fcntl, json, os, signal, subprocess, sys, time
from pathlib import Path

def event(path, **fields):
    with path.with_suffix(".events.lock").open("a") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        if path.exists() and path.stat().st_size>=1048576:
            path.replace(path.with_suffix(".old"))
        with path.open("a") as fp:
            print(json.dumps(dict(time=time.time(),**fields)),file=fp,flush=True)
            if os.getenv("LISPM_AUDIT_MODE")=="sync":
                os.fsync(fp.fileno())

def stop_group(proc):
    with contextlib.suppress(ProcessLookupError):
        os.killpg(proc.pid,signal.SIGTERM)
        try:
            proc.wait(timeout=.35)
        except subprocess.TimeoutExpired:
            pass
        with contextlib.suppress(ProcessLookupError):
            os.killpg(proc.pid,signal.SIGKILL)
    proc.wait()

def manage(commands,record,*,limit=3,parent=False,env=None,cwd=None,heartbeats=None,main_stdin=False):
    """commands maps names to (argv, restartable). Main owns all other children."""
    children={}
    heartbeats=heartbeats or {}
    watches={}
    losses=collections.defaultdict(collections.deque)
    due={key:0 for key in commands}
    stopping=False
    original=os.getppid()
    def end(*_):
        nonlocal stopping
        stopping=True
    for sig in (signal.SIGTERM,signal.SIGINT,signal.SIGHUP):
        signal.signal(sig,end)
    # Signals wake the selector even while the desktop event loop is stalled.
    rd,wr=os.pipe()
    os.set_blocking(wr,False)
    old=signal.set_wakeup_fd(wr)
    signal.signal(signal.SIGCHLD,lambda *_:None)
    try:
        while not stopping and (not parent or os.getppid()==original):
            now=time.monotonic()
            for name,when in list(due.items()):
                if when>now or stopping:
                    continue
                argv,restart=commands[name]
                environment=env
                if name in heartbeats:
                    path,seconds=heartbeats[name]
                    path.unlink(missing_ok=True)
                    environment=dict(env,LISPM_HEARTBEAT=str(path))
                    watches[name]=(now+seconds,None)
                child=subprocess.Popen(argv,stdin=None if main_stdin and name=="main" else subprocess.DEVNULL,env=environment,cwd=cwd,
                                       start_new_session=True)
                children[name]=child
                del due[name]
                record(name,"restarted" if when else "started",child.pid,None)
            for name,proc in list(children.items()):
                code=proc.poll()
                if code is None and name in watches:
                    deadline,stamp=watches[name]
                    path,seconds=heartbeats[name]
                    try:
                        current=path.lstat().st_mtime_ns
                    except FileNotFoundError:
                        current=None
                    if current is not None and current!=stamp:
                        watches[name]=(now+seconds,current)
                    elif now>=deadline:
                        record(name,"heartbeat-timeout",proc.pid,None)
                        stop_group(proc)
                        code=124
                if code is None:
                    continue
                watches.pop(name,None)
                stop_group(proc)
                del children[name]
                record(name,"exited",proc.pid,code)
                if code and commands[name][1]:
                    history=losses[name]
                    while history and now-history[0]>60:
                        history.popleft()
                    history.append(now)
                    if len(history)<=limit:
                        due[name]=now+min(8,.25*2**(len(history)-1))
                        record(name,"backoff",None,len(history))
                        continue
                    record(name,"circuit-open",None,code)
                if name=="main":
                    return code if code>=0 else 128-code
            delay=min([.25 if parent else 2.0]+[max(.01,v-time.monotonic()) for v in due.values()]
                      +[max(.01,v-time.monotonic()) for v,_ in watches.values()])
            if select.select([rd],[],[],delay if parent or due or watches else None)[0]:
                os.read(rd,4096)
        return 143
    finally:
        for proc in children.values():
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid,signal.SIGTERM)
        until=time.monotonic()+.35
        for proc in children.values():
            with contextlib.suppress(subprocess.TimeoutExpired):
                proc.wait(timeout=max(0,until-time.monotonic()))
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid,signal.SIGKILL)
            proc.wait()
        signal.set_wakeup_fd(old)
        os.close(rd)
        os.close(wr)

def kernel():
    parser=argparse.ArgumentParser()
    parser.add_argument("program",type=Path)
    parser.add_argument("directory",type=Path)
    parser.add_argument("--restarts",type=int,default=3,choices=range(0,9))
    a=parser.parse_args()
    os.umask(0o077)
    root=a.directory.absolute()
    root.mkdir(mode=0o700,parents=True,exist_ok=True)
    if root.is_symlink() or root.stat().st_uid!=os.getuid() or root.stat().st_mode & 0o077:
        parser.error("private 0700 directory required")
    sock=root/"kernel.sock"
    with (root/"kernel.lock").open("a") as guard:
        fcntl.flock(guard,fcntl.LOCK_EX|fcntl.LOCK_NB)
        if sock.exists() and (sock.is_symlink() or not sock.is_socket()):
            parser.error("unexpected socket path")
        def notify(name,state,pid,code):
            event(root/"kernel.jsonl",state=state,pid=pid,code=code)
            print(state,pid,code,flush=True)
        return manage({"main":([str(a.program.resolve()),"--socket",str(sock)],True)},
                      notify,limit=a.restarts)

if __name__=="__main__":
    sys.exit(kernel())
