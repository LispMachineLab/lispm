# SPDX-License-Identifier: AGPL-3.0-or-later
"""macOS libproc measurements scoped to one supervised session and its descendants."""
import ctypes as c
import os,time

lib=c.CDLL("/usr/lib/libproc.dylib",use_errno=True)

class Usage(c.Structure):
    _fields_=[("uuid",c.c_uint8*16)]+[(k,c.c_uint64) for k in
        "user system pkg idle pageins wired resident footprint start exit child_user child_system child_pkg child_idle child_pageins elapsed disk_read disk_write".split()]

def usage(pid):
    u=Usage()
    if lib.proc_pid_rusage(pid,2,c.byref(u)):
        raise OSError(c.get_errno(),f"proc_pid_rusage {pid}")
    return u

def sample(root=None,required=()):
    todo=[root or os.getpid()]
    records={}
    while todo:
        pid=todo.pop()
        if pid in records: continue
        if len(records)>=512: raise RuntimeError("process limit")
        u=usage(pid)
        children=(c.c_int*512)()
        n=lib.proc_listchildpids(pid,children,c.sizeof(children))
        if n<0 or n>=len(children): raise OSError("child enumeration incomplete")
        todo.extend(children[:n])
        name=c.create_string_buffer(256)
        lib.proc_name(pid,name,len(name))
        fds=(c.c_uint64*4096)()
        length=lib.proc_pidinfo(pid,1,0,fds,c.sizeof(fds))
        records[pid]=dict(start=u.start,name=name.value.decode(errors="replace"),
            rss=u.resident,footprint=u.footprint,cpu_ticks=u.user+u.system,
            fd=length//8 if 0<length<c.sizeof(fds) else None)
    if set(required)-records.keys(): raise OSError("missing supervised process")
    rows=list(records.values())
    return dict(timestamp=time.monotonic(),process_count=len(rows),processes=records,
                rss_kib=sum(r["rss"] for r in rows)//1024,
                footprint_bytes=sum(r["footprint"] for r in rows),
                fd_count=sum(r["fd"] for r in rows) if all(r["fd"] is not None for r in rows) else None)

def survivors(records):
    result=[]
    for pid,row in records.items():
        if pid==os.getpid(): continue
        try: u=usage(pid)
        except ProcessLookupError: continue
        if u.start==row["start"] and not u.exit: result.append(pid)
    return result

def cpu_percent(previous,current):
    """CPU time for stable PID/start pairs. One fully occupied core is 100%."""
    if not previous or current["timestamp"]<=previous["timestamp"]: return None
    scale=(c.c_uint32*2)()
    if c.CDLL(None).mach_timebase_info(scale) or not scale[1]: return None
    ticks=0
    for pid,item in current["processes"].items():
        old=previous["processes"].get(pid)
        if old and old["start"]==item["start"]:
            ticks+=item["cpu_ticks"]-old["cpu_ticks"]
    return round(100*ticks*scale[0]/scale[1]/1e9/(current["timestamp"]-previous["timestamp"]),3)
