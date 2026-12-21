# SPDX-License-Identifier: AGPL-3.0-or-later
"""One delegated editing session. No implicit retries or application launch."""
import asyncio as a
import json
import os
import shutil
from collections import deque
from pathlib import Path
from retained import stop_child


class Backend:
    def __init__(self, hub, service="org.lispm.esl"):
        self.service = service
        self.hub = hub
        self.worker = self.peer = self.active = None

    @staticmethod
    def capabilities():
        return {"available":bool(shutil.which("emacs")), "version":1,
                "operations":["info","read","insert","delete","replace","cursor","select",
                              "undo","redo","find","checkpoint","save"]}

    async def start(self, root, document=None):
        if self.worker or self.peer:
            raise RuntimeError("already started")
        if not self.capabilities()["available"]:
            raise FileNotFoundError("optional ESL unavailable")
        self.uncertain=False
        self.seen=deque(maxlen=256)
        self.closing=False
        self.revision=None
        env=dict(os.environ,LISPM_ESL_SUPPORT=str(root))
        env.pop("LISPM_ESL_DOCUMENT",None)
        if document is not None:
            if not document.is_absolute() or document.is_symlink() or not document.is_file():
                raise ValueError("owner must select an existing document")
            env["LISPM_ESL_DOCUMENT"]=str(document.resolve())
        root.mkdir(mode=0o700, parents=True, exist_ok=True)
        if root.is_symlink() or root.stat().st_uid != os.getuid() or root.stat().st_mode & 0o077:
            raise ValueError("unsafe ESL recovery directory")
        self.worker = await a.create_subprocess_exec(
            "emacs", "-Q", "--batch", "-l", str(Path(__file__).with_name("backend.el")),
            env=env,
            stdin=-1, stdout=-1)
        try:
            identity = json.loads(await a.wait_for(self.worker.stdout.readline(), 5))
            self.identity=identity.copy()
            self.peer = await self.hub.client("org.lispm.esl.owner")
            self.peer.on_event("request", self.request)
            await self.peer.register(self.service, ["document.edit"])
            return identity
        except BaseException:
            await self.close()
            raise

    async def request(self, data, _):
        body = data.get("params")
        payload = json.dumps(body, ensure_ascii=True).encode()
        if self.closing: return
        if not isinstance(body,dict) or any(body.get(k)!=v for k,v in self.identity.items()):
            return await self.peer.reply(data["id"], {"error":"unauthorized"})
        if self.uncertain or self.worker.returncode is not None:
            return await self.peer.reply(data["id"], {"error":"reopen-required"})
        key=body.get("request")
        if not isinstance(key,str) or not 1<=len(key)<=64 or key in self.seen:
            return await self.peer.reply(data["id"], {"error":"duplicate-or-invalid"})
        if self.active or len(payload)>8192 or data["method"]!="document.edit":
            return await self.peer.reply(data["id"], {"error":"busy-or-invalid"})
        self.seen.append(key)
        self.active = a.current_task()
        try:
            try:
                self.worker.stdin.write(payload+b"\n")
                await a.wait_for(self.worker.stdin.drain(), .25)
                raw = await a.wait_for(self.worker.stdout.readline(), 1.3)
                reply = json.loads(raw)
            except a.CancelledError:
                # A late response must never become the next operation's reply.
                self.uncertain=True
                await a.shield(stop_child(self.worker))
                raise
            except (OSError, ValueError, a.TimeoutError):
                self.uncertain=True
                # Unknown outcome invalidates the whole stream, including late replies.
                await stop_child(self.worker)
                reply = {"error":"unknown"}
            state=reply.get("state",{})
            revision=state.get("revision")
            changed=revision is not None and self.revision!=revision
            if changed: self.revision=revision
            if changed and body.get("operation")!="info":
                try:
                    await a.wait_for(self.peer.publish("esl.changed",
                        dict(document=state["id"],revision=revision)),.3)
                except (OSError,RuntimeError,a.TimeoutError): pass
            await self.peer.reply(data["id"], reply)
        finally:
            self.active = None

    async def close(self):
        self.closing=True
        if self.active:
            await a.gather(self.active, return_exceptions=True)
        if self.peer:
            await self.peer.close()
        await stop_child(self.worker)
        self.peer = self.worker = None
