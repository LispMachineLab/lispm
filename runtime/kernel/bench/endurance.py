#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Independent disposable stdio kernel supervisor. Never signals the desktop."""
import argparse, json, math, os, re, select, subprocess, tempfile, time
from pathlib import Path
clock = time.monotonic
args = argparse.ArgumentParser()
args.add_argument("--seconds", type=int, default=86400)
args.add_argument("--desktop-pid", type=int)
args.add_argument("--fault-period", type=int, default=900)
args.add_argument("--program", default="build/lispm-kernel")
opt = args.parse_args()
start = clock()
serial = 0
p = None
desktop_start = None

def log(event, **fields):
    print(json.dumps(dict(event=event, elapsed=round(clock()-start, 5), **fields)), flush=True)

def sample(pid):
    if not pid:
        return None
    try:
        data = subprocess.check_output(["ps","-o","rss=,%cpu=,etime=,lstart=","-p",str(pid)],
                                       stderr=subprocess.DEVNULL, timeout=2).decode().split(None,3)
        return dict(rss_kb=int(data[0]), cpu_pct=float(data[1]), uptime=data[2], started=data[3].strip())
    except (OSError, subprocess.SubprocessError, ValueError, IndexError):
        return None

def line():
    global buf
    deadline = clock()+8
    while b"\n" not in buf:
        if not select.select([p.stdout], [], [], max(0,deadline-clock()))[0]:
            raise TimeoutError("no frame in 8 seconds")
        data = os.read(p.stdout.fileno(),65536)
        if not data:
            raise EOFError("kernel disconnected")
        buf += data
        if len(buf)>1048576:
            raise ValueError("frame overflow")
    raw,buf = buf.split(b"\n",1)
    return raw.decode()

def send(frame):
    p.stdin.write((frame+"\n").encode())
    p.stdin.flush()

def launch():
    global p, buf
    buf = b""
    t = clock()
    p = subprocess.Popen([opt.program], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    hello = line()
    if not hello.startswith("(hello ") or ":rmr-v2" not in hello:
        raise ValueError("missing RMR capability")
    log("start", pid=p.pid, startup_ms=1000*(clock()-t))

def stats():
    global desktop_start
    send("(stats)")
    row = line()
    if not row.startswith("(stats "):
        raise ValueError(row)
    fields = {k:int(v) for k,v in re.findall(r":([a-z-]+) (\d+)",row)}
    desktop = sample(opt.desktop_pid)
    if desktop:
        desktop_start = desktop_start or desktop["started"]
    log("sample",pid=p.pid, kernel=sample(p.pid), stats=fields, desktop=desktop,
        desktop_restart_or_exit=(not desktop or desktop_start!=desktop["started"]) if desktop_start else None)
    if fields["requests"] or fields["credits"] or fields["blocked"]:
        raise ValueError("leaked requests")

def batch(n):
    global serial
    t = clock()
    lat = []
    for offset in range(0,n,48):
        pending = {}
        frames = []
        for j in range(min(n-offset,48)):
            serial += 1
            pending[serial] = clock()
            frames.append(f"(submit {serial} echo {serial} :owner {j%4} :priority {j%11-5} :ttl 4000)")
        send("\n".join(frames))
        while pending:
            row = line()
            match = re.fullmatch(r"\(done (\d+) success (\d+)\)", row)
            if not match or match[1]!=match[2]:
                raise ValueError(row)
            key = int(match[1])
            if key not in pending:
                raise ValueError(f"duplicate or unknown {key}")
            lat.append((clock()-pending.pop(key))*1000)
    lat.sort()
    log("batch", count=n, last_id=serial, jobs_s=n/(clock()-t),
        ms=[lat[math.ceil(len(lat)*q)-1] for q in (.5,.95,.99)],
        missing=0, duplicate_results=0, failures=0)
    stats()

def fault(receipt):
    global serial
    serial += 1
    # Append once before the process dies. No lost external action is retried.
    script = f"echo {serial} >> receipt; echo ack; exec sleep 1"
    send(f'(submit {serial} exec (:program "/bin/sh" :args ("-c" "{script}") :cwd {json.dumps(str(receipt.parent)+"/")}))')
    ack = line()
    if not ack.startswith(f"(chunk {serial} ") or "ack" not in ack:
        raise ValueError(ack)
    t = clock()
    p.kill()
    p.wait(timeout=4)
    launch()
    send(f"(submit {serial+1} echo 1)")
    if line()!=f"(done {serial+1} success 1)":
        raise ValueError("recovery failed")
    serial += 1
    rows = receipt.read_text().splitlines()
    if len(rows)!=len(set(rows)) or rows[-1]!=str(serial-1):
        raise ValueError("duplicate or missing receipt")
    log("recovered",ms=1000*(clock()-t), ambiguous_lost=1, receipts=len(rows), duplicates=0)

try:
    with tempfile.TemporaryDirectory() as tmp:
        launch()
        for size in (100,1000,10000):
            batch(size)
        next_fault = 0
        while clock()-start < opt.seconds:
            if clock()>=next_fault:
                fault(Path(tmp)/"receipt")
                next_fault=clock()+max(2,opt.fault_period)
            batch(1000)
            time.sleep(1)
        stats()
        send("(quit)")
        if p.wait(timeout=5):
            raise ValueError("unclean exit")
        log("complete", submitted=serial)
except Exception as exc:
    log("abort",reason=str(exc), timeout=isinstance(exc,TimeoutError), last_issued=serial)
    raise
finally:
    if p and p.poll() is None:
        p.kill()
        p.wait()
