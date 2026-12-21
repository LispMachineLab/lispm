# SPDX-License-Identifier: AGPL-3.0-or-later
"""Unified IPC protocol v1 shared definitions.

Every message is one UTF-8 JSON object on one line.  Legacy RMR IV
messages (no "v" member) remain valid so existing clients keep working.

Request:   {"v":1,"id":N,"op":"call","params":{...},"session":"...","epoch":E}
Response:  {"v":1,"id":N,"ok":true,"result":...}
Error:     {"v":1,"id":N,"ok":false,"error":{"code":...,"message":...,
                                             "retryable":bool,"detail":...}}
Event:     {"v":1,"event":"name","data":{...}}
"""
from __future__ import annotations

import json
import re
import time

PROTOCOL_VERSION = 1
MAX_LINE = 131072
MAX_JSON_DEPTH = 32

# Structured error codes.  A client may branch on these codes.
INVALID_REQUEST = "invalid-request"
UNKNOWN_METHOD = "unknown-method"
UNKNOWN_SERVICE = "unknown-service"
UNSUPPORTED_VERSION = "unsupported-version"
UNAUTHORIZED = "unauthorized"
NOT_FOUND = "not-found"
CONFLICT = "conflict"
SATURATED = "saturated"
BACKPRESSURE = "backpressure"
DUPLICATE = "duplicate"
TIMEOUT = "timeout"
CANCELLED = "cancelled"
STALE = "stale"
DISCONNECTED = "disconnected"
UNAVAILABLE = "unavailable"
FAILED = "failed"
LOST = "lost"
REJECTED = "rejected"
INTERNAL = "internal"

NAME_RE = re.compile(r"[a-z][a-z0-9.-]{0,95}\Z")
TOPIC_RE = re.compile(r"[a-zA-Z0-9_.*-]{1,96}\Z")
ALLOWED_OPS = {
    "hello", "ping", "discover", "register", "unregister", "call", "cancel",
    "reply", "publish", "subscribe", "unsubscribe", "sync", "stats",
    "session.close",
}
MAX_PENDING_PER_CLIENT = 16
MAX_FORWARD_PER_SERVICE = 64
OUT_QUEUE_LIMIT = 128
DEFAULT_TIMEOUT_MS = 30000
MAX_TIMEOUT_MS = 120000


class ProtocolError(Exception):
    """A request that must be answered with a structured error."""

    def __init__(self, code, message, retryable=False, detail=None):
        super().__init__(message)
        self.code = code
        self.message = message
        self.retryable = retryable
        self.detail = detail

    def as_dict(self):
        return error_payload(self.code, self.message, self.retryable, self.detail)


def error_payload(code, message, retryable=False, detail=None):
    row = {"code": code, "message": str(message), "retryable": bool(retryable)}
    if detail is not None:
        row["detail"] = detail
    return row


def ok(rid, result=None, **extra):
    row = {"v": PROTOCOL_VERSION, "id": rid, "ok": True}
    if result is not None:
        row["result"] = result
    row.update(extra)
    return row


def error(rid, code, message, retryable=False, detail=None, **extra):
    row = {"v": PROTOCOL_VERSION, "id": rid, "ok": False,
           "error": error_payload(code, message, retryable, detail)}
    row.update(extra)
    return row


def event(name, data=None, **extra):
    row = {"v": PROTOCOL_VERSION, "event": name, "ts": round(time.time(), 3)}
    if data is not None:
        row["data"] = data
    row.update(extra)
    return row


def dumps(obj):
    return json.dumps(obj, separators=(",", ":"), ensure_ascii=False)


def loads(line):
    value = json.loads(line)
    if not isinstance(value, dict):
        raise ValueError("message is not an object")
    return value


def depth_ok(value, limit=MAX_JSON_DEPTH):
    stack = [(value, 1)]
    while stack:
        item, depth = stack.pop()
        if depth > limit:
            return False
        if isinstance(item, dict):
            stack.extend((v, depth + 1) for v in item.values())
        elif isinstance(item, list):
            stack.extend((v, depth + 1) for v in item)
    return True


def valid_name(name):
    return isinstance(name, str) and bool(NAME_RE.fullmatch(name))


def valid_id(rid):
    return type(rid) is int and 0 < rid < 2 ** 31


def valid_version(version):
    return type(version) is int and 1 <= version <= 1000


def topic_matches(pattern, topic):
    if pattern in ("*", topic):
        return True
    if pattern.endswith(".*"):
        return topic.startswith(pattern[:-1])
    if pattern.endswith("*"):
        return topic.startswith(pattern[:-1])
    return False


def validate_request(obj):
    """Validate a protocol v1 request.  Return normalized fields."""
    if obj.get("v") != PROTOCOL_VERSION:
        raise ProtocolError(UNSUPPORTED_VERSION,
                            "Only protocol version 1 is supported",
                            detail={"supported": [PROTOCOL_VERSION]})
    if not depth_ok(obj):
        raise ProtocolError(INVALID_REQUEST, "Message is nested too deeply")
    op = obj.get("op")
    if op not in ALLOWED_OPS:
        raise ProtocolError(UNKNOWN_METHOD, "Unknown operation %r" % (op,))
    rid = obj.get("id")
    if not valid_id(rid):
        raise ProtocolError(INVALID_REQUEST, "id must be a positive 31-bit integer")
    params = obj.get("params", {})
    if params is None:
        params = {}
    if not isinstance(params, dict):
        raise ProtocolError(INVALID_REQUEST, "params must be an object")
    session = obj.get("session")
    if session is not None and not isinstance(session, str):
        raise ProtocolError(INVALID_REQUEST, "session must be a string")
    epoch = obj.get("epoch")
    if epoch is not None and type(epoch) is not int:
        raise ProtocolError(INVALID_REQUEST, "epoch must be an integer")
    return op, rid, params, session, epoch
