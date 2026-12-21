# SPDX-License-Identifier: AGPL-3.0-or-later
"""LispM Unified IPC broker.

One asynchronous, line-oriented JSON broker connects:

  * RMR IV (built-in supervised SBCL kernel service, "org.lispm.rmr")
  * LDS (separate process, registers "org.lispm.lds")
  * LispM Desktop core (separate SBCL process, "org.lispm.desktop")
  * GNU Emacs and the original desktop bridge (async Elisp client)
  * Launch Services (lapp.py) and native/legacy applications

Design points:
  * Service registration and discovery, versioned protocol (v1).
  * Request correlation with per-request timeouts and cancellation.
  * Bounded outgoing queues and bounded in-flight tables.  A slow client is
    disconnected; a full service returns a structured backpressure error.
  * Sessions with resume tokens and epochs.  A reconnected session gets a new
    epoch, a state-sync snapshot and rejection of messages from old epochs.
  * Process isolation: services run as separate processes; the broker binds a
    private 0600 Unix socket (or inherited descriptors) and has no network
    listener.
  * Legacy RMR IV JSON messages (no "v") keep their old states and fields.

Run:  python3 -I runtime/ipc/broker.py --socket /path/to/broker.sock [--kernel PATH]
"""
from __future__ import annotations

import argparse
import asyncio as a
import collections
import itertools
import json
import shutil
import os
import re
import signal
import socket
import stat
import sys
import time
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import protocol as P  # noqa: E402

DEFAULT_KERNEL = HERE.parent / "kernel/build/lispm-kernel"
RMR_SERVICE = "org.lispm.rmr"
RMR_ALIASES = ("rmr",)
KERNEL_STATES = {"starting", "online", "offline", "circuit-open"}


class Pending:
    __slots__ = ("kind", "conn", "rid", "uid", "start", "timer", "service",
                 "method", "params", "session")

    def __init__(self, kind, conn, rid, start, uid=None, timer=None,
                 service=None, method=None, params=None, session=None):
        self.kind = kind          # "legacy" | "v1-rmr" | "forward"
        self.conn = conn
        self.rid = rid
        self.uid = uid
        self.start = start
        self.timer = timer
        self.service = service
        self.method = method
        self.params = params
        self.session = session


class ServiceEntry:
    __slots__ = ("name", "version", "methods", "metadata", "conn", "generation",
                 "registered", "state", "inflight")

    def __init__(self, name, version, methods, metadata, conn, generation):
        self.name = name
        self.version = version
        self.methods = methods
        self.metadata = metadata
        self.conn = conn
        self.generation = generation
        self.registered = time.time()
        self.state = "online"
        self.inflight = 0

    def snapshot(self):
        return {"name": self.name, "version": self.version,
                "methods": list(self.methods), "metadata": self.metadata,
                "owner": self.conn.owner if self.conn else None,
                "state": self.state, "generation": self.generation,
                "registered": round(self.registered, 3)}


class SessionRecord:
    __slots__ = ("id", "owner", "epoch", "created", "last_seen", "subscriptions",
                 "role", "resume_until", "closed")

    def __init__(self, sid, owner, role):
        self.id = sid
        self.owner = owner
        self.role = role
        self.epoch = 1
        self.created = time.monotonic()
        self.last_seen = self.created
        self.subscriptions = set()
        self.resume_until = None
        self.closed = False


class Connection:
    """One line-oriented peer with a bounded outbound queue."""

    def __init__(self, broker, owner, name, reader, writer, inherited=False):
        self.broker = broker
        self.owner = owner
        self.owner_id = next(broker.owner_serial)
        self.name = name
        self.reader = reader
        self.writer = writer
        self.inherited = inherited
        self.mode = "unknown"        # unknown | legacy | v1
        self.out = a.Queue(maxsize=P.OUT_QUEUE_LIMIT)
        self.pump_task = None
        self.ids = {}                # legacy client request id -> kernel uid
        self.v1_pending = {}         # v1 request id -> Pending (calls only)
        self.session = None
        self.services = set()        # registered names owned by this conn
        self.closed = False
        self.dropped = 0
        self.identity = None
        self.worker = None
        self.tasks = {}
        self.highwater = 0
        self.seen = collections.OrderedDict()
        self._pumping = False

    # -- outbound ---------------------------------------------------------
    def enqueue(self, row):
        if self.closed:
            return False
        try:
            self.out.put_nowait(row)
        except a.QueueFull:
            self.dropped += 1
            self.broker.stats["dropped"] = self.broker.stats.get("dropped", 0) + 1
            # Backpressure: disconnect a peer that cannot keep up.
            self.abort()
            return False
        return True

    def send_legacy(self, state, rid=0, **data):
        return self.enqueue(dict(state=state, id=rid, **data))

    def send_v1(self, row):
        return self.enqueue(row)

    def abort(self):
        if self.closed:
            return
        self.closed = True
        try:
            self.writer.transport.abort()
        except Exception:
            try:
                self.writer.close()
            except Exception:
                pass

    async def pump(self):
        try:
            while not self.writer.is_closing() and not self.closed:
                row = await self.out.get()
                self.writer.write((P.dumps(row) + "\n").encode("utf-8"))
                await a.wait_for(self.writer.drain(), 5)
        except (OSError, a.TimeoutError, ConnectionError, a.CancelledError):
            self.abort()
        except Exception:
            self.abort()


class Broker:
    def __init__(self, kernel_path=None, enable_rmr=True, *,
                 session_grace=15.0, out_limit=P.OUT_QUEUE_LIMIT):
        self.pool = None
        self.usage = {}
        self.kernel_path = Path(kernel_path) if kernel_path else DEFAULT_KERNEL
        self.enable_rmr = enable_rmr
        self.session_grace = session_grace
        self.out_limit = out_limit
        self.clients = set()                 # legacy compatibility (all conns)
        self.conns = {}                      # owner key -> Connection (socket mode)
        self.services = {}                   # name -> ServiceEntry
        self.sessions = {}                   # sid -> SessionRecord
        self.pending = {}                    # kernel uid -> Pending (legacy + v1)
        self.forwards = {}                   # forward id -> Pending
        self.serial = itertools.count(1)
        self.owner_serial = itertools.count(1)
        self.fwd_serial = itertools.count(1)
        self.generation_serial = itertools.count(1)
        self.proc = None
        self.next_inspection = 0.0
        self.epoch = 0                       # RMR kernel generation (legacy)
        self.rmr_state = "starting"
        self.last_stats = {}
        self.stopping = False
        self.started = time.time()
        self.stats = {"accepted": 0, "completed": 0, "rejected": 0, "dropped": 0,
                      "stale": 0, "cancelled": 0, "timed_out": 0, "resumed": 0}
        self._session_reaper = None

    # -- announcements ----------------------------------------------------
    def announce_rmr(self, state):
        self.rmr_state = state
        for c in list(self.clients):
            if c.mode in ("unknown", "legacy"):
                c.send_legacy(state, epoch=self.epoch)
            elif c.mode == "v1" and self._subscribed(c, "rmr.state"):
                c.send_v1(P.event("rmr.state",
                                  {"state": state, "epoch": self.epoch}))
        self.publish_internal("rmr.state", {"state": state, "epoch": self.epoch})

    # legacy alias used by old Router tests
    def announce(self, state):
        self.announce_rmr(state)

    def _subscribed(self, conn, topic):
        if conn.session is None:
            return False
        return any(P.topic_matches(p, topic) for p in conn.session.subscriptions)

    def publish_internal(self, topic, data, exclude=None):
        for c in list(self.clients):
            if c is exclude or c.mode != "v1" or c.session is None:
                continue
            if self._subscribed(c, topic):
                c.send_v1(P.event(topic, data, topic=topic))

    def publish_topic(self, topic, data, exclude=None):
        self.publish_internal(topic, data, exclude=exclude)

    # -- RMR kernel supervision ------------------------------------------
    def write(self, line):
        if self.rmr_state != "online" or self.proc is None:
            return False
        stream = self.proc.stdin
        if stream.is_closing() or stream.transport.get_write_buffer_size() > 32768:
            return False
        stream.write((line + "\n").encode("utf-8"))
        return True

    def finish(self, uid, state, value=None):
        """Settle a kernel request.  STATE is a legacy word or v1 error code."""
        entry = self.pending.pop(uid, None)
        if entry is None:
            return
        if entry.timer is not None:
            entry.timer.cancel()
        elapsed = round((time.monotonic() - entry.start) * 1000, 3)
        self.stats["completed"] += 1
        if entry.kind == "managed":
            task = entry.params
            if state == "success" and value is None:
                state = "unknown"
            task.update(terminal=True,state=state,elapsed_ms=elapsed,
                        result=value if state=="success" else None,
                        error=None if state=="success" else (state if value in (None,"nil") else value))
            return
        if entry.kind == "legacy":
            conn, rid = entry.conn, entry.rid
            conn.ids.pop(rid, None)
            conn.send_legacy(state, rid, elapsed_ms=elapsed)
            return
        conn, rid = entry.conn, entry.rid
        if conn.v1_pending.get(rid) is entry:
            conn.v1_pending.pop(rid, None)
        if state in ("success", "ok"):
            conn.send_v1(P.ok(rid, {"elapsed_ms": elapsed}))
        else:
            code = {"cancelled": P.CANCELLED, "lost": P.LOST,
                    "rejected": P.REJECTED, "timeout": P.TIMEOUT,
                    "failed": P.FAILED, "error": P.FAILED}.get(state, P.FAILED)
            conn.send_v1(P.error(rid, code, "RMR job ended: %s" % state,
                                 retryable=code in (P.LOST, P.TIMEOUT, P.UNAVAILABLE),
                                 detail={"state": state, "elapsed_ms": elapsed}))

    def finish_forward(self, fid, ok, result=None, error=None):
        entry = self.forwards.pop(fid, None)
        if entry is None:
            return False
        if entry.timer is not None:
            entry.timer.cancel()
        svc = self.services.get(entry.service)
        if svc is not None and svc.inflight > 0:
            svc.inflight -= 1
        conn, rid = entry.conn, entry.rid
        if conn.v1_pending.get(rid) is entry:
            conn.v1_pending.pop(rid, None)
        if not conn.closed:
            if ok:
                conn.send_v1(P.ok(rid, result))
            else:
                conn.send_v1(P.error(rid, (error or {}).get("code", P.FAILED),
                                     (error or {}).get("message", "Service call failed"),
                                     bool((error or {}).get("retryable", False)),
                                     (error or {}).get("detail")))
        return True

    def _schedule_timeout(self, entry, seconds):
        loop = a.get_running_loop()
        if entry.kind == "forward":
            def expire():
                fid = entry.uid
                if fid in self.forwards:
                    self.finish_forward(fid, False, error={
                        "code": P.TIMEOUT, "message": "Service call timed out",
                        "retryable": True})
                    svc = self.services.get(entry.service)
                    if svc and svc.conn and not svc.conn.closed:
                        svc.conn.send_v1(P.event("cancel", {"id": fid}))
            entry.timer = loop.call_later(seconds, expire)
        else:
            def expire():
                if self.pending.get(entry.uid) is entry:
                    self.stats["timed_out"] += 1
                    if entry.kind == "legacy":
                        self.write("(cancel %s)" % entry.uid)
                        self.finish(entry.uid, "timeout")
                    else:
                        self.write("(cancel %s)" % entry.uid)
                        self.finish(entry.uid, "timeout")
            entry.timer = loop.call_later(seconds, expire)

    def finish_all_lost(self):
        for uid in list(self.pending):
            self.finish(uid, "lost")
        for fid in list(self.forwards):
            self.finish_forward(fid, False, error={
                "code": P.LOST, "message": "Service disconnected",
                "retryable": True})

    async def heartbeat(self):
        while not self.stopping:
            self.write("(stats)")
            await a.sleep(2)

    async def supervise(self):
        failures = collections.deque()
        while not self.stopping:
            pulse = None
            try:
                env = dict(os.environ, **getattr(self,"kernel_env",{}))
                if self.pool:
                    env.update(LISPM_IV_POOL=self.pool, LISPM_IV_ROLE="broker")
                for key in ("LISPM_RMR_SOCKET", "LISPM_RMR_AUDIT"):
                    env.pop(key, None)
                self.proc = p = await a.create_subprocess_exec(
                    str(self.kernel_path), env=env,
                    stdin=a.subprocess.PIPE, stdout=a.subprocess.PIPE,limit=1024*1024)
                hello = await a.wait_for(p.stdout.readline(), 5)
                if b":rmr-v3" not in hello:
                    raise RuntimeError("missing RMR handshake")
                self.epoch += 1
                self.announce_rmr("online")
                pulse = a.create_task(self.heartbeat())
                while not self.stopping:
                    data = await a.wait_for(p.stdout.readline(), 8)
                    if not data:
                        raise RuntimeError("kernel disconnected")
                    line = data.decode("utf-8", "replace").strip()
                    match = re.match(r"\(done (\d+) ([a-z-]+)", line)
                    if match:
                        uid = int(match.group(1))
                        entry = self.pending.get(uid)
                        value = None
                        if entry and entry.kind == "managed":
                            token = line[match.end():-1].strip()
                            if entry.method=="worker" and match[2]=="success":
                                exit_match = re.match(r"\(:exit (\d+) ",token)
                                if (not exit_match or exit_match[1]!="0" or entry.session
                                        or "answer" not in entry.params):
                                    self.finish(uid,"failed","worker-failure")
                                    continue
                                value = entry.params.pop("answer")
                            elif re.fullmatch(r"[0-9]{1,16}",token):
                                value = int(token)
                            elif re.fullmatch(r"[a-z-]{1,64}",token):
                                value = token
                        self.finish(uid, match.group(2), value)
                    elif line.startswith("(chunk "):
                        prefix = re.match(r'\(chunk (\d+) "',line)
                        if prefix:
                            uid = int(prefix[1])
                            worker = self.pending.get(uid)
                            if worker and worker.method=="worker":
                                try:
                                    self.worker_output(worker,line[prefix.end()-1:-1])
                                except ValueError:
                                    self.write(f"(cancel {uid})")
                                    self.finish(uid,"failed","worker-output")
                            continue
                        chunk = re.fullmatch(r"\(chunk (\d+) (\d{1,6})\)",line)
                        entry = chunk and self.pending.get(int(chunk[1]))
                        if entry and entry.kind=="managed":
                            events = entry.params["events"]
                            if len(events)<64:
                                events.append(dict(sequence=len(events),value=int(chunk[2])))
                    elif line.startswith("(rmr-tasks "):
                        # Only inspect fields emitted by runtime.lisp. Never evaluate
                        # printed Lisp or expose another owner's inspection rows.
                        for row in re.finditer(
                                r'\(:id (\d+) :owner (\d+) :generation (\d+) :application "([a-z0-9.-]+)" '
                                r':job :[a-z-]+ :workload :[a-z-]+ :state :?([a-z-]+) :cost (\d+) '
                                r':parent (?:nil|\d+) :dependencies (?:nil|\([0-9 ]*\)) :priority (-?\d+)',line):
                            entry=self.pending.get(int(row[1]))
                            if (entry and entry.kind=="managed" and entry.conn.owner_id==int(row[2])
                                    and int(row[3])==self.epoch and entry.conn.identity[0]==row[4]):
                                entry.params.update(state=row[5],kernelCost=int(row[6]),kernelPriority=int(row[7]))
                    elif line.startswith("(stats "):
                        stats = dict(re.findall(r":([a-z-]+) (\d+)", line))
                        self.last_stats = stats
                        for c in list(self.clients):
                            if c.mode in ("unknown", "legacy"):
                                c.send_legacy("stats", metrics=stats)
                            elif c.mode == "v1" and self._subscribed(c, "rmr.stats"):
                                c.send_v1(P.event("rmr.stats", {"metrics": stats}))
            except (OSError, RuntimeError, a.TimeoutError, ValueError) as err:
                print("RMR:", repr(err), file=sys.stderr)
            finally:
                self.announce_rmr("offline")
                if pulse:
                    pulse.cancel()
                self.finish_all_lost()
                if self.proc:
                    try:
                        self.proc.stdin.close()
                    except Exception:
                        pass
                    try:
                        await a.wait_for(self.proc.wait(), 1)
                    except a.TimeoutError:
                        if self.proc.returncode is None:
                            self.proc.kill()
                        await self.proc.wait()
                    self.proc = None
            if self.stopping:
                return
            now = time.monotonic()
            failures.append(now)
            while failures and now - failures[0] > 60:
                failures.popleft()
            if len(failures) > 3:
                self.announce_rmr("circuit-open")
                return
            await a.sleep(0.25 * 2 ** (len(failures) - 1))

    # -- legacy protocol (RMR IV router compatibility) -------------------
    def request(self, c, obj):
        """Handle a legacy message exactly as RMR IV's router did."""
        if type(obj) is not dict:
            return c.send_legacy("invalid")
        rid, op = obj.get("id"), obj.get("op")
        if type(rid) is not int or not 0 < rid < 2 ** 31:
            return c.send_legacy("invalid")
        if op == "discover":
            svc = [{"name": RMR_SERVICE, "version": 1, "state": self.rmr_state,
                    "methods": ["echo", "wait", "stats"]}]
            return c.send_legacy("services", rid, services=["wait", "echo", "stats"],
                                 application=c.name, unified=svc)
        if op == "cancel":
            if rid not in c.ids:
                return c.send_legacy("unknown", rid)
            if not self.write("(cancel %s)" % c.ids[rid]):
                c.send_legacy("busy", rid)
            return
        if rid in c.ids:
            return c.send_legacy("duplicate", rid)
        if len(c.ids) >= P.MAX_PENDING_PER_CLIENT:
            return c.send_legacy("saturated", rid)
        value = obj.get("value", 0)
        if op not in ("wait", "echo") or type(value) is not int or not 0 <= value <= 30000:
            return c.send_legacy("invalid", rid)
        uid = next(self.serial)
        payload = str(value) if op == "echo" else "(:milliseconds %d)" % value
        if not self.write(
                '(submit %d %s %s :owner %s :generation %d :priority 0 '
                ':application "%s" :workload :foreground)'
                % (uid, op, payload, c.owner, self.epoch, c.name)):
            return c.send_legacy("unavailable", rid)
        entry = Pending("legacy", c, rid, time.monotonic(), uid=uid)
        self.pending[uid] = entry
        c.ids[rid] = uid
        self._schedule_timeout(entry, 45.0)

    # -- v1 protocol ------------------------------------------------------
    def _require_session_epoch(self, conn, session, epoch):
        if conn.session is None:
            raise P.ProtocolError(P.UNAUTHORIZED, "Send hello before this request")
        if session is not None and session != conn.session.id:
            raise P.ProtocolError(P.STALE, "Message belongs to another session",
                                  retryable=True,
                                  detail={"session": conn.session.id})
        if epoch is not None and epoch != conn.session.epoch:
            self.stats["stale"] += 1
            raise P.ProtocolError(P.STALE, "Message is from an old session epoch",
                                  retryable=True,
                                  detail={"epoch": conn.session.epoch})

    def _hello(self, conn, rid, params):
        client = params.get("client", conn.name or "org.lispm.client")
        if not P.valid_name(client):
            raise P.ProtocolError(P.INVALID_REQUEST, "Invalid client application id")
        if conn.identity and (client != conn.identity[0] or params.get("session")
                              or params.get("role","client")!="client"):
            raise P.ProtocolError(P.UNAUTHORIZED, "bound application")
        versions = params.get("protocol", [P.PROTOCOL_VERSION])
        if not isinstance(versions, list) or P.PROTOCOL_VERSION not in versions:
            raise P.ProtocolError(P.UNSUPPORTED_VERSION,
                                  "Only protocol version 1 is supported",
                                  detail={"supported": [P.PROTOCOL_VERSION]})
        role = params.get("role", "client")
        if role not in ("client", "service"):
            raise P.ProtocolError(P.INVALID_REQUEST, "role must be client or service")
        resume = params.get("session")
        resumed = False
        record = None
        if isinstance(resume, str):
            candidate = self.sessions.get(resume)
            if (candidate and not candidate.closed
                    and candidate.owner == client):
                previous = self._connection_for_session(candidate.id)
                if previous is not None and previous is not conn:
                    previous.session = None
                    previous.abort()
                candidate.epoch += 1
                candidate.last_seen = time.monotonic()
                candidate.resume_until = None
                candidate.role = role
                record = candidate
                resumed = True
                self.stats["resumed"] += 1
        if record is None:
            sid = uuid.uuid4().hex[:16]
            record = SessionRecord(sid, client, role)
            self.sessions[sid] = record
        conn.session = record
        conn.owner = client
        conn.name = client
        conn.mode = "v1"
        result = {
            "session": record.id, "epoch": record.epoch,
            "protocol": P.PROTOCOL_VERSION, "resumed": resumed,
            "state": self.rmr_state, "rmr_epoch": self.epoch,
            "services": self.service_snapshots(),
            "limits": {"pending": P.MAX_PENDING_PER_CLIENT,
                       "forward_per_service": P.MAX_FORWARD_PER_SERVICE,
                       "out_queue": P.OUT_QUEUE_LIMIT,
                       "line_bytes": P.MAX_LINE},
        }
        conn.send_v1(P.ok(rid, result))
        if resumed:
            conn.send_v1(P.event("session.resumed", {
                "session": record.id, "epoch": record.epoch,
                "state": self.rmr_state, "services": self.service_snapshots()}))

    def _connection_for_session(self, sid):
        for c in self.clients:
            if c.session is not None and c.session.id == sid:
                return c
        return None

    def service_snapshots(self):
        rows = [svc.snapshot() for svc in self.services.values()]
        rows.append({"name": RMR_SERVICE, "version": 1, "owner": "lispm-rmr",
                     "methods": ["echo", "wait", "stats"], "state": self.rmr_state,
                     "generation": self.epoch, "builtin": True})
        rows.sort(key=lambda r: r["name"])
        return rows

    def _register(self, conn, rid, params):
        name = params.get("name")
        version = params.get("version", 1)
        methods = params.get("methods", [])
        metadata = params.get("metadata", {})
        if not P.valid_name(name):
            raise P.ProtocolError(P.INVALID_REQUEST, "Invalid service name")
        if not P.valid_version(version):
            raise P.ProtocolError(P.INVALID_REQUEST, "version must be an integer 1..1000")
        if not isinstance(methods, list) or not all(isinstance(m, str) and m for m in methods):
            raise P.ProtocolError(P.INVALID_REQUEST, "methods must be a list of names")
        if not isinstance(metadata, dict):
            raise P.ProtocolError(P.INVALID_REQUEST, "metadata must be an object")
        if name in (RMR_SERVICE,) or name in RMR_ALIASES:
            raise P.ProtocolError(P.CONFLICT, "Service name is reserved")
        old = self.services.get(name)
        if old is not None:
            if old.conn is conn and old.state == "online":
                raise P.ProtocolError(P.CONFLICT, "Service is already registered")
            if old.state == "online" and old.conn is not None and not old.conn.closed:
                raise P.ProtocolError(P.CONFLICT, "Service name is in use",
                                      retryable=True)
        gen = next(self.generation_serial)
        entry = ServiceEntry(name, version, methods, metadata, conn, gen)
        self.services[name] = entry
        conn.services.add(name)
        conn.send_v1(P.ok(rid, {"name": name, "version": version,
                                "generation": gen, "state": "online"}))
        self.publish_topic("service.registered", entry.snapshot())

    def _unregister(self, conn, rid, params):
        name = params.get("name")
        entry = self.services.get(name)
        if entry is None:
            raise P.ProtocolError(P.NOT_FOUND, "Unknown service")
        if entry.conn is not conn:
            raise P.ProtocolError(P.UNAUTHORIZED, "Service is owned by another session")
        self._remove_service(entry, "offline")
        conn.send_v1(P.ok(rid, {"name": name, "state": "offline"}))

    def _remove_service(self, entry, state):
        entry.state = state
        entry.conn.services.discard(entry.name)
        if self.services.get(entry.name) is entry:
            del self.services[entry.name]
        for fid, pend in list(self.forwards.items()):
            if pend.service == entry.name:
                self.finish_forward(fid, False, error={
                    "code": P.UNAVAILABLE, "message": "Service went away",
                    "retryable": True})
        self.publish_topic("service.offline",
                           {"name": entry.name, "state": state,
                            "generation": entry.generation})

    def _call(self, conn, rid, params):
        to = params.get("to")
        method = params.get("method")
        args = params.get("params", {})
        timeout_ms = params.get("timeout_ms", P.DEFAULT_TIMEOUT_MS)
        if not isinstance(to, str) or not to:
            raise P.ProtocolError(P.INVALID_REQUEST, "to must be a service name")
        if not isinstance(method, str) or not method:
            raise P.ProtocolError(P.INVALID_REQUEST, "method must be a name")
        if args is None:
            args = {}
        if not isinstance(args, dict):
            raise P.ProtocolError(P.INVALID_REQUEST, "params must be an object")
        if type(timeout_ms) is not int or not 1 <= timeout_ms <= P.MAX_TIMEOUT_MS:
            raise P.ProtocolError(P.INVALID_REQUEST, "timeout_ms out of range")
        if len(conn.v1_pending) >= P.MAX_PENDING_PER_CLIENT:
            self.stats["rejected"] += 1
            raise P.ProtocolError(P.SATURATED, "Too many pending requests",
                                  retryable=True)
        if rid in conn.v1_pending:
            raise P.ProtocolError(P.DUPLICATE, "Request id is already pending")
        if to in (RMR_SERVICE,) or to in RMR_ALIASES:
            return self._call_rmr(conn, rid, method, args, timeout_ms)
        entry = self.services.get(to)
        if entry is None or entry.state != "online" or entry.conn is None or entry.conn.closed:
            raise P.ProtocolError(P.UNKNOWN_SERVICE, "Unknown or offline service %s" % to,
                                  retryable=True, detail={"service": to})
        # Reject wait cycles before adding an edge. No locks or awaits.
        stack, visited = [entry.conn], set()
        while stack:
            peer = stack.pop()
            if peer is conn:
                raise P.ProtocolError(P.CONFLICT, "Circular service call")
            if peer not in visited:
                visited.add(peer)
                for pending in peer.v1_pending.values():
                    dest = self.services.get(pending.service)
                    if dest and dest.conn:
                        stack.append(dest.conn)
        if entry.methods and method not in entry.methods:
            raise P.ProtocolError(P.UNKNOWN_METHOD,
                                  "Service %s has no method %s" % (to, method),
                                  detail={"service": to, "method": method})
        if entry.inflight >= P.MAX_FORWARD_PER_SERVICE:
            self.stats["rejected"] += 1
            raise P.ProtocolError(P.BACKPRESSURE, "Service is at capacity",
                                  retryable=True, detail={"service": to})
        fid = next(self.fwd_serial)
        pend = Pending("forward", conn, rid, time.monotonic(), uid=fid,
                       service=to, method=method, params=args)
        self.forwards[fid] = pend
        conn.v1_pending[rid] = pend
        entry.inflight += 1
        ok = entry.conn.send_v1(P.event("request", {
            "id": fid, "method": method, "params": args,
            "from": conn.owner, "from_session": conn.session.id if conn.session else None,
            "timeout_ms": timeout_ms}))
        if not ok:
            self.forwards.pop(fid, None)
            entry.inflight = max(0, entry.inflight - 1)
            conn.v1_pending.pop(rid, None)
            raise P.ProtocolError(P.BACKPRESSURE, "Service queue is full",
                                  retryable=True, detail={"service": to})
        self._schedule_timeout(pend, timeout_ms / 1000.0)
        self.stats["accepted"] += 1

    @staticmethod
    def worker_output(entry, token):
        # Restricted numeric worker format, independent of pipe fragmentation.
        if len(token)>4096:
            raise ValueError("worker chunk limit")
        text = json.loads(token)
        lines = (entry.session + text).split("\n")
        entry.session = lines.pop()
        if len(entry.session)>22:
            raise ValueError("worker line limit")
        task = entry.params
        events = task["events"]
        for line in lines:
            if not re.fullmatch("[PR] [0-9]{1,16}",line) or "answer" in task:
                raise ValueError("bad worker output")
            value = int(line[2:])
            if line[0]=="R":
                task["answer"] = value
            elif len(events)<64:
                events.append(dict(sequence=len(events),value=value))
            else:
                raise ValueError("progress limit")

    def managed(self, conn, rid, method, args):
        """Private manager-bound endpoints only. A receipt is not kernel admission."""
        if not conn.identity:
            raise P.ProtocolError(P.UNAUTHORIZED, "manager grant required")
        app, instance, grants = conn.identity
        def reply(**fields):
            conn.send_v1(P.ok(rid, dict(instance=instance, **fields)))

        def lookup(key):
            if not isinstance(key, str) or key not in conn.tasks:
                raise P.ProtocolError(P.UNAUTHORIZED, "no such owned task")
            return conn.tasks[key]

        def require(test):
            if not test:
                raise P.ProtocolError(P.INVALID_REQUEST, "invalid managed job")

        if method == "task.discover":
            return reply(version=1, jobs=["echo","wait"]+(["worker"] if conn.worker else []), grants=sorted(grants),
                         epoch=self.epoch, health=self.rmr_state, application=app)
        if method not in grants:
            raise P.ProtocolError(P.UNAUTHORIZED, "operation denied")
        if method in ("task.status", "task.cancel"):
            task = lookup(args.get("task"))
            if not task["terminal"] and time.monotonic()>=self.next_inspection:
                self.next_inspection=time.monotonic()+.05
                self.write("(rmr-tasks)")
            if method == "task.cancel" and not task["terminal"]:
                if not self.write("(cancel %d)" % task["uid"]):
                    raise P.ProtocolError(P.UNAVAILABLE, "cancel not sent")
                task["cancelRequested"] = True
            return reply(**{k:v for k,v in task.items() if k!="answer"})
        require(method == "task.submit" and "task.status" in grants)
        require(set(args) <= {"job","value","chunks","priority","cost","ttl","dependencies",
                              "parent","workload","sequence","epoch"})
        def number(key, default, lo, hi):
            n = args.get(key, default)
            require(type(n) is int and lo <= n <= hi)
            return n
        if self.rmr_state != "online" or number("epoch",0,0,2**63) != self.epoch:
            raise P.ProtocolError(P.STALE, "rediscover kernel")
        seq = number("sequence",0,1,2**53)
        if seq <= conn.highwater:
            raise P.ProtocolError(P.DUPLICATE, "submission sequence already consumed")
        job = args.get("job")
        require(job in ("wait","echo","worker"))
        if job=="worker" and not conn.worker:
            raise P.ProtocolError(P.UNAUTHORIZED,"no authorized worker")
        value = number("value",0,0,120000 if job=="wait" else 2**53-1)
        chunks = number("chunks",0,0,64 if job=="wait" else 0)
        cost = number("cost",1,1,16)
        priority = number("priority",0,-100,100)
        ttl = number("ttl",30000,1,P.MAX_TIMEOUT_MS)
        kind = args.get("workload","foreground")
        require(kind in ("foreground","io","compute","index","maintenance"))
        deps = args.get("dependencies",[])
        require(isinstance(deps,list) and len(deps)<=32)
        parent = args.get("parent")
        links = [lookup(k) for k in deps + ([parent] if parent is not None else [])]
        require(all(t["epoch"]==self.epoch and t["job"]!="worker" for t in links))
        ids = [t["uid"] for t in links]
        require(len(set(ids))==len(ids))
        if sum(not t["terminal"] for t in conn.tasks.values()) >= P.MAX_PENDING_PER_CLIENT:
            raise P.ProtocolError(P.SATURATED, "managed task limit")
        uid = next(self.serial)
        key = uuid.uuid4().hex
        payload = str(value) if job=="echo" else f"(:milliseconds {value} :chunks {chunks})"
        wire_job = job
        if job=="worker":
            executable=shutil.which("sbcl")
            require(executable and os.path.isabs(executable))
            def quoted(s):
                require(isinstance(s,str) and len(s)<=2048 and s.isprintable())
                return json.dumps(s,ensure_ascii=False)
            payload=(f'(:program {quoted(executable)} :args ("--noinform" "--no-sysinit" '
                     f'"--no-userinit" "--script" {quoted(conn.worker)} "{value}") '
                     ':env ("LANG=en_US.UTF-8" "PATH=/usr/bin:/bin"))')
            wire_job="exec"
        policy = " :parent %d" % ids.pop() if parent is not None else ""
        if ids:
            policy += " :dependencies (" + " ".join(map(str,ids)) + ")"
        line = (f'(submit {uid} {wire_job} {payload} :owner {conn.owner_id} :generation {self.epoch}'
                f' :application "{app}" :workload :{kind} :priority {priority} :cost {cost}'
                f' :ttl {ttl}{policy})')
        if not self.write(line):
            raise P.ProtocolError(P.UNAVAILABLE, "kernel backpressure")
        while len(conn.tasks)>=256:
            del conn.tasks[next(k for k,v in conn.tasks.items() if v["terminal"])]
        conn.highwater = seq
        task = dict(task=key,job=job,uid=uid,sequence=seq,epoch=self.epoch,state="submitted",
                    terminal=False,events=[],priority=priority,cost=cost,workload=kind)
        conn.tasks[key] = task
        pending = Pending("managed",conn,rid,time.monotonic(),uid=uid,params=task,method=job,session="")
        self.pending[uid] = pending
        self._schedule_timeout(pending,ttl/1000+0.25)
        self.stats["accepted"] += 1
        reply(**task)

    def _call_rmr(self, conn, rid, method, args, timeout_ms):
        if method.startswith("task."):
            return self.managed(conn,rid,method,args)
        if conn.identity and (method!="stats" or "stats" not in conn.identity[2]):
            raise P.ProtocolError(P.UNAUTHORIZED,"managed calls only")
        if self.rmr_state != "online" or self.proc is None:
            raise P.ProtocolError(P.UNAVAILABLE, "RMR service is %s" % self.rmr_state,
                                  retryable=True, detail={"state": self.rmr_state})
        if method == "stats":
            conn.send_v1(P.ok(rid, {"state": self.rmr_state, "epoch": self.epoch,
                                    "metrics": self.last_stats}))
            return
        if method == "discover":
            row = [s for s in self.service_snapshots() if s["name"] == RMR_SERVICE][0]
            conn.send_v1(P.ok(rid, row))
            return
        if method not in ("echo", "wait"):
            raise P.ProtocolError(P.UNKNOWN_METHOD, "RMR has no method %s" % method)
        value = args.get("value", 0)
        if type(value) is not int or not 0 <= value <= 30000:
            raise P.ProtocolError(P.INVALID_REQUEST, "value must be an integer 0..30000")
        uid = next(self.serial)
        payload = str(value) if method == "echo" else "(:milliseconds %d)" % value
        line = ('(submit %d %s %s :owner %d :generation %d :priority 0 '
                ':application "%s" :workload :foreground :ttl %d)'
                % (uid, method, payload, conn.owner_id, self.epoch,
                   conn.session.owner if conn.session else conn.name, timeout_ms))
        if not self.write(line):
            raise P.ProtocolError(P.UNAVAILABLE, "RMR input is not writable",
                                  retryable=True)
        pend = Pending("v1-rmr", conn, rid, time.monotonic(), uid=uid)
        self.pending[uid] = pend
        conn.v1_pending[rid] = pend
        self._schedule_timeout(pend, timeout_ms / 1000.0)
        self.stats["accepted"] += 1

    def _reply(self, conn, rid, obj):
        """A service answers a forwarded request.

        Replies get no acknowledgement: the broker's forward id space is
        independent of the service's own request ids, so an ack with the
        forward id would collide with an unrelated pending call.
        """
        fid = obj.get("id")
        entry = self.forwards.get(fid)
        if entry is None or fid not in self.forwards:
            self.stats["stale"] += 1
            self.publish_topic("ipc.stale", {"id": fid, "from": conn.owner,
                                             "reason": "unknown-request"})
            return
        svc = self.services.get(entry.service)
        if svc is None or svc.conn is not conn:
            self.stats["stale"] += 1
            self.publish_topic("ipc.stale", {"id": fid, "from": conn.owner,
                                             "reason": "wrong-owner"})
            return
        is_ok = bool(obj.get("ok", "error" not in obj))
        if is_ok:
            self.finish_forward(fid, True, result=obj.get("result"))
        else:
            err = obj.get("error")
            if not isinstance(err, dict) or not err.get("code"):
                err = {"code": P.FAILED, "message": "Service returned an error"}
            self.finish_forward(fid, False, error=err)

    def _cancel(self, conn, rid, params):
        target = params.get("id")
        if not P.valid_id(target):
            raise P.ProtocolError(P.INVALID_REQUEST, "id must be a positive integer")
        entry = conn.v1_pending.get(target)
        if entry is None:
            conn.send_v1(P.ok(rid, {"cancelled": False, "reason": "not-pending"}))
            return
        self.stats["cancelled"] += 1
        if entry.kind == "forward":
            fid = entry.uid
            svc = self.services.get(entry.service)
            if svc and svc.conn and not svc.conn.closed:
                svc.conn.send_v1(P.event("cancel", {"id": fid}))
            self.finish_forward(fid, False, error={
                "code": P.CANCELLED, "message": "Request cancelled",
                "retryable": False})
            conn.send_v1(P.ok(rid, {"cancelled": True}))
        else:
            uid = entry.uid
            conn.v1_pending.pop(target, None)
            self.pending.pop(uid, None)
            if entry.timer:
                entry.timer.cancel()
            self.write("(cancel %s)" % uid)
            if entry.kind == "legacy":
                conn.ids.pop(target, None)
                conn.send_legacy("cancelled", target)
            else:
                conn.send_v1(P.error(target, P.CANCELLED, "Request cancelled"))
            conn.send_v1(P.ok(rid, {"cancelled": True}))

    def _subscribe(self, conn, rid, params, add=True):
        topics = params.get("topics")
        if isinstance(topics, str):
            topics = [topics]
        if not isinstance(topics, list) or not all(
                isinstance(t, str) and P.TOPIC_RE.fullmatch(t) for t in topics):
            raise P.ProtocolError(P.INVALID_REQUEST, "topics must be a list of topic names")
        for t in topics:
            if add:
                conn.session.subscriptions.add(t)
            else:
                conn.session.subscriptions.discard(t)
        conn.send_v1(P.ok(rid, {"topics": sorted(conn.session.subscriptions)}))

    def _publish(self, conn, rid, params):
        topic = params.get("topic")
        data = params.get("data", {})
        if not isinstance(topic, str) or not P.TOPIC_RE.fullmatch(topic):
            raise P.ProtocolError(P.INVALID_REQUEST, "Invalid topic")
        if topic.endswith(".*") or topic.endswith("*"):
            raise P.ProtocolError(P.INVALID_REQUEST, "Cannot publish to a wildcard topic")
        self.publish_topic(topic, data, exclude=None)
        conn.send_v1(P.ok(rid, {"topic": topic}))

    def _sync(self, conn, rid):
        conn.send_v1(P.ok(rid, {
            "session": conn.session.id, "epoch": conn.session.epoch,
            "state": self.rmr_state, "rmr_epoch": self.epoch,
            "services": self.service_snapshots(),
            "subscriptions": sorted(conn.session.subscriptions),
            "pending": len(conn.v1_pending), "protocol": P.PROTOCOL_VERSION}))

    async def handle_v1(self, conn, obj):
        op, rid, params, session, epoch = P.validate_request(obj)
        conn.mode = "v1"
        if conn.identity and not (op in ("hello","ping","session.close") or
                (op=="call" and params.get("to")==RMR_SERVICE)):
            raise P.ProtocolError(P.UNAUTHORIZED,"restricted endpoint")
        if op == "hello":
            if conn.session:
                raise P.ProtocolError(P.CONFLICT, "Session already established")
            self._hello(conn, rid, params)
            return
        self._require_session_epoch(conn, session, epoch)
        if op != "reply":
            if rid in conn.seen or rid in conn.v1_pending:
                raise P.ProtocolError(P.DUPLICATE, "Repeated request in this epoch")
            conn.seen[rid] = True
            if len(conn.seen) > 512:
                conn.seen.popitem(last=False)
        if op == "ping":
            conn.send_v1(P.ok(rid, {"pong": True, "state": self.rmr_state}))
        elif op == "discover":
            name = params.get("name")
            rows = self.service_snapshots()
            if name is not None:
                rows = [r for r in rows if r["name"] == name]
                if not rows:
                    raise P.ProtocolError(P.UNKNOWN_SERVICE, "Unknown service %s" % name,
                                          retryable=True)
                row = rows[0]
                want = params.get("version")
                if want is not None and not P.valid_version(want):
                    raise P.ProtocolError(P.INVALID_REQUEST, "Invalid version")
                if want is not None and row["version"] != want:
                    raise P.ProtocolError(P.UNSUPPORTED_VERSION,
                                          "Service version mismatch",
                                          detail={"available": row["version"],
                                                  "requested": want})
            conn.send_v1(P.ok(rid, {"services": rows, "protocol": P.PROTOCOL_VERSION}))
        elif op == "register":
            self._register(conn, rid, params)
        elif op == "unregister":
            self._unregister(conn, rid, params)
        elif op == "call":
            self._call(conn, rid, params)
        elif op == "reply":
            self._reply(conn, rid, obj)
        elif op == "cancel":
            self._cancel(conn, rid, params)
        elif op == "subscribe":
            self._subscribe(conn, rid, params, add=True)
        elif op == "unsubscribe":
            self._subscribe(conn, rid, params, add=False)
        elif op == "publish":
            self._publish(conn, rid, params)
        elif op == "sync":
            self._sync(conn, rid)
        elif op == "stats":
            conn.send_v1(P.ok(rid, {
                "clients": len(self.clients), "services": len(self.services),
                "pending": len(self.pending), "forwards": len(self.forwards),
                "epoch": self.epoch, "rmr": self.rmr_state, "counters": self.stats, "admission": self.usage}))
        elif op == "session.close":
            conn.send_v1(P.ok(rid, {"closed": True}))
            conn.session.closed = True
            self.sessions.pop(conn.session.id, None)
            conn.abort()

    async def dispatch(self, conn, obj):
        if obj.get("v") is not None:
            try:
                await self.handle_v1(conn, obj)
            except P.ProtocolError as err:
                self.stats["rejected"] += 1
                rid = obj.get("id") if P.valid_id(obj.get("id")) else 0
                conn.send_v1(P.error(rid, err.code, err.message, err.retryable, err.detail))
            except (ValueError, RecursionError):
                conn.send_v1(P.error(0, P.INVALID_REQUEST, "Malformed message"))
            except (OSError, ConnectionError):
                conn.abort()
            return
        if conn.identity:
            return conn.abort()
        # legacy RMR IV message
        conn.mode = "legacy"
        try:
            self.request(conn, obj)
        except (ValueError, RecursionError):
            conn.send_legacy("invalid")

    # -- connection lifecycle ---------------------------------------------
    async def serve_connection(self, conn, owner=None, name=None):
        self.clients.add(conn)
        conn.pump_task = a.create_task(conn.pump())
        conn.pump_task.add_done_callback(lambda _: conn.closed or conn.abort())
        if conn.mode in ("unknown", "legacy"):
            conn.send_legacy(self.rmr_state, epoch=self.epoch)
        try:
            while not conn.closed:
                line = await conn.reader.readline()
                if not line:
                    break
                if len(line) > P.MAX_LINE:
                    if conn.mode == "v1":
                        conn.send_v1(P.error(0, P.INVALID_REQUEST, "Message too large"))
                    else:
                        conn.send_legacy("invalid")
                    break
                try:
                    obj = P.loads(line.decode("utf-8"))
                except (ValueError, UnicodeDecodeError, RecursionError):
                    if conn.mode == "v1":
                        conn.send_v1(P.error(0, P.INVALID_REQUEST, "Malformed JSON"))
                    else:
                        conn.send_legacy("invalid")
                    continue
                await self.dispatch(conn, obj)
                await a.sleep(0)
        except (ValueError, OSError, ConnectionError, a.LimitOverrunError,
                a.IncompleteReadError):
            pass
        finally:
            await self.close_connection(conn)

    async def close_connection(self, conn):
        if conn.closed and conn not in self.clients:
            return
        conn.closed = True
        self.clients.discard(conn)
        if conn.session is not None and not conn.session.closed:
            conn.session.last_seen = time.monotonic()
            conn.session.resume_until = conn.session.last_seen + self.session_grace
        # settle this connection's pending calls
        for rid in list(conn.ids):
            uid = conn.ids.pop(rid)
            entry = self.pending.pop(uid, None)
            if entry is not None:
                if entry.timer:
                    entry.timer.cancel()
                self.write("(cancel %s)" % uid)
        if conn.identity:
            for task in conn.tasks.values():
                if not task["terminal"]:
                    self.write("(cancel %d)" % task["uid"])
                    self.finish(task["uid"],"unknown")
        for rid, entry in list(conn.v1_pending.items()):
            conn.v1_pending.pop(rid, None)
            if entry.kind == "forward":
                fid = entry.uid
                svc = self.services.get(entry.service)
                if svc and svc.conn and not svc.conn.closed:
                    svc.conn.send_v1(P.event("cancel", {"id": fid}))
                self.finish_forward(fid, False, error={
                    "code": P.DISCONNECTED, "message": "Caller disconnected",
                    "retryable": True})
            else:
                uid = entry.uid
                self.pending.pop(uid, None)
                if entry.timer:
                    entry.timer.cancel()
                self.write("(cancel %s)" % uid)
        for name in list(conn.services):
            svc = self.services.get(name)
            if svc is not None and svc.conn is conn:
                self._remove_service(svc, "offline")
        if conn.pump_task is not None:
            conn.pump_task.cancel()
        try:
            conn.writer.close()
        except Exception:
            pass
        if conn.pump_task is not None:
            await a.gather(conn.pump_task, return_exceptions=True)

    # old Router.serve signature (owner, name, reader, writer)
    async def serve(self, owner, name, reader, writer):
        conn = Connection(self, str(owner), name, reader, writer)
        await self.serve_connection(conn)

    async def serve_socket_client(self, reader, writer, owner=None):
        name = owner or "org.lispm.client"
        conn = Connection(self, owner if owner is not None else name, name,
                          reader, writer)
        await self.serve_connection(conn)

    # -- session reaper ---------------------------------------------------
    async def reap_sessions(self):
        while not self.stopping:
            await a.sleep(max(1.0, self.session_grace / 3))
            now = time.monotonic()
            for sid, rec in list(self.sessions.items()):
                if rec.closed:
                    self.sessions.pop(sid, None)
                elif rec.resume_until is not None and now > rec.resume_until:
                    if self._connection_for_session(sid) is None:
                        self.sessions.pop(sid, None)

    # -- entry points -----------------------------------------------------
    async def run_stdio(self, pairs):
        self._session_reaper = a.create_task(self.reap_sessions())
        watch = a.create_task(self.supervise()) if self.enable_rmr else None
        try:
            await a.gather(*(self.serve_connection(
                Connection(self, owner, owner, r, w, inherited=True))
                for owner, r, w in pairs))
        finally:
            self.stopping = True
            if watch:
                watch.cancel()
                await a.gather(watch, return_exceptions=True)
            self._session_reaper.cancel()
            await a.gather(self._session_reaper, return_exceptions=True)

    async def run_socket(self, path, announce=True):
        path = Path(path)
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        parent = path.parent.lstat()
        if (not stat.S_ISDIR(parent.st_mode) or parent.st_uid != os.getuid()
                or parent.st_mode & 0o077):
            raise PermissionError("broker requires a private, user-owned directory")
        # Passing an already bound descriptor avoids asyncio unlinking an
        # existing live endpoint. Never chmod an arbitrary parent directory.
        listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        identity = None
        try:
            old_umask = os.umask(0o077)
            try:
                listener.bind(str(path))
            finally:
                os.umask(old_umask)
            identity = path.lstat()
            os.chmod(path, 0o600)
            server = await a.start_unix_server(self.serve_socket_client, sock=listener,
                                               limit=P.MAX_LINE)
        except BaseException:
            listener.close()
            if identity is not None:
                self._remove_endpoint(path, identity)
            raise
        self._session_reaper = a.create_task(self.reap_sessions())
        watch = a.create_task(self.supervise()) if self.enable_rmr else None
        loop = a.get_running_loop()
        stop = a.Event()
        self._stop_event = stop
        for sig in (signal.SIGINT, signal.SIGTERM):
            try:
                loop.add_signal_handler(sig, stop.set)
            except NotImplementedError:
                pass
        if announce:
            print("IPC broker listening at %s" % path, file=sys.stderr, flush=True)
        try:
            async with server:
                await stop.wait()
        finally:
            self.stopping = True
            if watch:
                watch.cancel()
                await a.gather(watch, return_exceptions=True)
            self._session_reaper.cancel()
            await a.gather(self._session_reaper, return_exceptions=True)
            for conn in list(self.clients):
                await self.close_connection(conn)
            self._remove_endpoint(path, identity)

    @staticmethod
    def _remove_endpoint(path, identity):
        try:
            current = path.lstat()
            if stat.S_ISSOCK(current.st_mode) and os.path.samestat(current, identity):
                path.unlink()
        except FileNotFoundError:
            pass

    async def stop(self):
        self.stopping = True
        ev = getattr(self, "_stop_event", None)
        if ev is not None:
            ev.set()


# Legacy name used by runtime/iv/router.py and its tests.
Router = Broker


async def _main(argv):
    parser = argparse.ArgumentParser(description="LispM Unified IPC broker")
    parser.add_argument("--socket", help="Unix domain socket path to listen on")
    parser.add_argument("--kernel", default=os.environ.get("LISPM_KERNEL_PROGRAM"),
                        help="RMR IV kernel executable")
    parser.add_argument("--no-rmr", action="store_true", help="Do not start the RMR kernel")
    parser.add_argument("--session-grace", type=float, default=15.0)
    parser.add_argument("channels", nargs="*", help="Inherited channel specs name=fd")
    args = parser.parse_args(argv)
    broker = Broker(args.kernel, enable_rmr=not args.no_rmr,
                    session_grace=args.session_grace)
    if args.socket:
        await broker.run_socket(args.socket)
        return
    if not args.channels:
        reader = a.StreamReader(limit=P.MAX_LINE)
        loop = a.get_running_loop()
        await loop.connect_read_pipe(lambda: a.StreamReaderProtocol(reader), sys.stdin.buffer)
        trans, proto = await loop.connect_write_pipe(a.streams.FlowControlMixin, sys.stdout.buffer)
        pairs = [(os.getenv("LISPM_APPLICATION_ID", "org.lispm.monitor"), reader,
                  a.StreamWriter(trans, proto, None, loop))]
    else:
        if len(args.channels) > 8:
            raise ValueError("session limit")
        pairs = []
        for spec in args.channels:
            name, fd = spec.split("=", 1)
            stream = await a.open_connection(sock=socket.socket(fileno=int(fd)),
                                             limit=P.MAX_LINE)
            pairs.append((name, *stream))
    await broker.run_stdio(pairs)


if __name__ == "__main__":
    a.run(_main(sys.argv[1:]))
