# SPDX-License-Identifier: AGPL-3.0-or-later
"""Exercise the actual CLI with two inherited capabilities."""
import contextlib
import json
from pathlib import Path
import socket
import subprocess
import sys


def expect(stream,state):
    while True:
        row=json.loads(stream.readline())
        if row["state"] not in ("starting","stats"):
            assert row["state"]==state,row
            return row


with contextlib.ExitStack() as stack:
    channels=[]
    files=[]
    for i in (1,2):
        left,right=socket.socketpair()
        stack.enter_context(left)
        stack.enter_context(right)
        left.settimeout(6)
        channels.append(right)
        files.append(stack.enter_context(left.makefile("rwb",buffering=0)))
    cmd=[sys.executable,"-I",str(Path(__file__).with_name("router.py"))]
    cmd.extend(f"org.lispm.client{i}={s.fileno()}" for i,s in enumerate(channels))
    proc=subprocess.Popen(cmd,pass_fds=[s.fileno() for s in channels])
    try:
        for s in channels:
            s.close()
        for i,f in enumerate(files):
            expect(f,"online")
            f.write(b'{"op":"discover","id":1}\n')
            assert expect(f,"services")["application"]==f"org.lispm.client{i}"
        for f in files:
            f.write(b'{"op":"wait","id":2,"value":250}\n')
        files[0].write(b'{"op":"cancel","id":2}\n')
        expect(files[0],"cancelled")
        expect(files[1],"success")
        stack.close()
        assert proc.wait(timeout=5)==0
        print("Two inherited clients, discovery, cancellation isolation and clean shutdown passed")
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
