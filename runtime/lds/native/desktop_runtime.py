# SPDX-License-Identifier: AGPL-3.0-or-later
import asyncio as a
import json
import sys
import time
import tempfile
import os
import xml.etree.ElementTree as ET
from pathlib import Path
HERE=Path(__file__).resolve().parent
sys.path[:0]=[str(HERE),str(HERE.parent)]
from profile_store import Profile
from budget import create_pool
from retained import Retained,LDS,stop_child,IPCError
from scene import pack,unpack,MAX_BYTES
from frames import sync_frames

def encode_frame(packet,seq):
    if any(len(group)>32768 for group in packet[1:]):
        raise ValueError("drawing operation limit")
    body=json.dumps([*packet,seq],ensure_ascii=False,allow_nan=False,separators=(",",":")).encode()
    if len(body)>MAX_BYTES:
        raise ValueError("drawing packet too large")
    return len(body).to_bytes(4,"big")+body

async def send_frame(stream,packet,seq):
    data=memoryview(encode_frame(packet,seq))
    for off in range(0,len(data),32768):
        stream.write(data[off:off+32768])
        await stream.drain()

class OwnerLost(Exception):
    """Never consume a late reply as the next operation."""

class Control:
    generation=0
    state=None
    desktop=False
    quit=False
    profile=None
    serial=0
    cutoff=0

    def __init__(self):
        self.surface_lock=a.Lock()

    def environment(self):
        env=os.environ.copy()
        env.pop("LISPM_GEN1",None)
        if getattr(self,"gen1",False): env["LISPM_GEN1"]="1"
        env.pop("LISPM_NATIVE_PICTURE",None)
        env.pop("LISPM_NATIVE_POSITION",None)
        if self.profile and self.profile.value.get("picture"):
            path=Path(self.profile.value["picture"])
            if path.is_file() and not path.is_symlink() and path.stat().st_size<=32*1024*1024:
                env.update(LISPM_NATIVE_PICTURE=str(path),LISPM_NATIVE_POSITION=self.profile.value["mode"])
        return env

    async def start_owner(self):
        self.cl=await a.create_subprocess_exec("sbcl","--noinform","--no-sysinit","--no-userinit","--script",
            str(HERE/"run.lisp"),*(["--desktop"] if self.desktop else []),stdin=-1,stdout=-1,limit=MAX_BYTES,env=self.environment())
        if self.profile:
            data=self.profile.value
            self.cl.stdin.write(f"strip {data.get('collapsed',0)} 0\n".encode())
            current=data.get("workspace",[1,1])[0]
            for index,(identity,values) in enumerate(data.get("spaces",[[1,[]]]),1):
                self.cl.stdin.write(f"space {index} {identity}\n".encode())
                for key,x,y in zip(("home","trash"),values[::2],values[1::2]):
                    self.cl.stdin.write(f"restore-{key} {x} {y}\n".encode())
            self.cl.stdin.write(f"workspace {current} {data.get('next_id',2)}\n".encode())

    async def recover_owner(self):
        now=time.monotonic()
        self.failures=[t for t in getattr(self,"failures",[]) if now-t<60]
        if len(self.failures)>=3: raise RuntimeError("desktop restart limit")
        self.failures.append(now)
        await stop_child(self.cl)
        await self.start_owner()
        drawing=await self.dispatch("size",self.width,self.height)
        self.state=await self.call("install",blob=self.packed(drawing))
        self.last_drawing=drawing
        self.cutoff=time.clock_gettime_ns(time.CLOCK_MONOTONIC)
        return await self.frame(self.generation)

    async def native(self,line):
        fields=line.split()
        if len(fields)!=6: return
        op,g,x,y,n,t=fields
        try: g,x,y,n,t=map(int,(g,x,y,n,t))
        except ValueError: return
        if n<=self.serial or not 0<g<2**53 or max(abs(x),abs(y))>65536: return
        self.serial=n
        if t<self.cutoff:
            return
        age=time.clock_gettime_ns(time.CLOCK_MONOTONIC)-t
        if age<0 or (age>750_000_000 and op!="size"):
            if self.state and self.desktop:
                await self.resync()
                return await self.frame(self.generation)
            return
        if op=="origin":
            if self.profile and self.desktop and g==self.generation:
                await self.save([x,y])
            return
        return await self.handle(f"{op} {g} {x} {y}")

    async def exchange(self,command):
        try:
            self.cl.stdin.write(command)
            await a.wait_for(self.cl.stdin.drain(),1)
            data=await a.wait_for(self.cl.stdout.readline(),2)
        except (a.TimeoutError,ConnectionError) as exc:
            raise OwnerLost() from exc
        if not data:
            raise OwnerLost()
        return data

    async def save(self,origin=None):
        current,next_id,spaces,collapsed=json.loads(await self.exchange(b"snapshot 0 0\n"))
        await self.workspace(spaces[current-1][0],[k for k,_ in spaces])
        await a.to_thread(self.profile.commit,[self.width,self.height],current,next_id,spaces,origin,collapsed)

    async def workspace(self,identity,live):
        token=(identity,tuple(live))
        if getattr(self,"synced_space",None)==token: return
        if getattr(self,"synced_space",None) is None:
            await self.svc.control.call(LDS,"session.attach",dict(display="frames-apps",
                width=8192,height=8192,cell_width=128,cell_height=128))
        await self.svc.control.call(LDS,"display.workspace",
            dict(display="frames-apps",workspace=identity,live=live))
        self.synced_space=token

    def request_quit(self):
        for key,(owner,task) in getattr(self,"running",{}).items():
            if owner.dirty and not task.done():
                self.activate_key=key
                owner.enqueue("review")
                return False
        self.quit=True
        return True

    async def dispatch(self,op,x,y):
        data=await self.exchange(f"{op} {x} {y}\n".encode())
        if not self.desktop:
            return json.loads(data)
        if data==b"quit\n":
            if not self.request_quit(): return await self.dispatch("resume",0,0)
            return
        svg=data.decode().rstrip()
        if svg.startswith("launch ") and getattr(self,"gen1",False):
            _,index,svg=svg.split(" ",2)
            await self.launch_essential(int(index))
        if not svg.endswith("</svg>"):
            raise ValueError("invalid desktop response")
        if op=="size":
            self.width,self.height=x,y
        return dict(width=self.width,height=self.height,prefix=svg,suffix="",icons=[],steps=[[None,None]])

    async def resync(self,restart=False):
        # SBCL retains selection and placement. Never restore transient menu
        # capture or resend an event whose acknowledgement was lost.
        self.state=None
        drawing=await self.dispatch("cancel",0,0)
        if restart:
            # Only the LDS binding transition is exclusive. RMR and app
            # computation continue. Never replay input or file operations.
            async with self.surface_lock:
                await self.svc.recover()
                previous=getattr(self,"synced_space",None)
                self.synced_space=None
                if previous: await self.workspace(previous[0],list(previous[1]))
                if hasattr(self,"restore_apps"): await self.restore_apps()
                self.frames=None
        self.state=await self.call("install",blob=self.packed(drawing))
        self.last_drawing=drawing
        self.cutoff=time.clock_gettime_ns(time.CLOCK_MONOTONIC)

    async def handle(self,line):
        try:
            packet=await self.route(line)
            if packet and self.profile and line.split()[0] in ("up","key","size"):
                await self.save()
            return packet
        except OwnerLost:
            if not self.desktop or not self.generation: raise
            return await self.recover_owner()
        except (IPCError,ConnectionError,a.TimeoutError):
            if not self.desktop or not self.generation or self.cl.returncode is not None:
                raise
            await self.resync(restart=True)
            return await self.frame(self.generation)

    async def route(self,line):
        op,g,x,y=line.split()
        g,x,y=map(int,(g,x,y))
        if op=="tick" and self.desktop and g==self.generation:
            drawing=await self.dispatch(op,0,0)
            if self.last_drawing==drawing: return
            self.state=await self.call("install",blob=self.packed(drawing))
            self.last_drawing=drawing
        elif op=="size":
            if g<=self.generation: return
            if not (120<=x<=8192 and 60<=y<=8192): return
            drawing=await self.dispatch(op,x,y)
            self.state=await self.call("install",blob=self.packed(drawing))
            self.last_drawing=drawing
            self.generation=g
        else:
            if not self.state or g!=self.generation or not g or op not in (("down","drag","up","cancel","context","key","double","scroll") if self.desktop else ("down","drag","up","cancel")): return
            # LDS owns the event lease. A timeout ends this session without
            # retrying the event or running the associated callback.
            scene,seq=self.state["scene"],self.state["sequence"]
            ack=await self.call("input",scene=scene,sequence=seq,requireFocus=op!="down",
                                action="click" if op in ("down","drag") else "clear",x=x,y=y)
            if not (ack.get("accepted") is True and ack.get("surface")=="desktop"
                    and ack.get("focus")=="desktop" and ack.get("scene")==scene
                    and ack.get("sequence")==seq+1):
                if ack.get("reason")=="focus":
                    await self.dispatch("cancel",0,0)
                    return
                if self.desktop:
                    await self.resync()
                    return await self.frame(g)
                else:
                    await self.dispatch("cancel",0,0)
                    self.state=None
                return
            self.state=ack
            feedback=await self.dispatch(op,x,y)
            if self.quit: return
            if self.desktop:
                if feedback!=self.last_drawing:
                    self.state=await self.call("install",blob=self.packed(feedback))
                    self.last_drawing=feedback
            else:
                self.actions=feedback["actions"]
            if not self.desktop and ack.get("selected") and not feedback["pressed"]:
                self.state=await self.call("input",scene=scene,sequence=seq+1,action="clear")
                if not self.state.get("accepted"): raise RuntimeError("lost scene")
        return await self.frame(g)

    def packed(self,drawing):
        # Only dispatch() produces this fixed desktop envelope. Do not cache
        # scene IDs, event leases or the control exerciser's mutable state.
        if not self.desktop or len(drawing["prefix"])>131072:
            return pack(drawing)
        key=(drawing["width"],drawing["height"],drawing["prefix"])
        if not hasattr(self,"packed_art"): self.packed_art={}
        if key not in self.packed_art:
            blob=pack(drawing)
            if len(self.packed_art)>=3:
                del self.packed_art[next(iter(self.packed_art))]
            self.packed_art[key]=blob
        return self.packed_art[key]

    def decode(self,blob):
        # Only immutable drawing data may be reused. Scene and focus leases
        # are checked separately on every event, including identical artwork.
        if not hasattr(self,"drawings"): self.drawings={}
        if blob in self.drawings:
            return self.drawings[blob]
        root=ET.fromstring(unpack(blob))
        rects=[]
        split=None
        if len(root)>65536: raise ValueError("too many drawing operations")
        for r in root:
            if r.get("data-surface")=="dialog": split=len(rects)
            if r.tag=="{http://www.w3.org/2000/svg}image" and r.get("href")=="picture":
                rects.append([*(int(r.get(k)) for k in ("x","y","width","height")),0,r.get("preserveAspectRatio")])
                continue
            if r.tag=="{http://www.w3.org/2000/svg}text":
                rects.append([int(r.get("x")),int(r.get("y")),int(r.get("font-size")),int(r.get("data-clip-width","0")),
                              int(r.get("fill")[1:],16),r.text or "",r.get("text-anchor")])
                continue
            if r.tag!="{http://www.w3.org/2000/svg}rect": raise ValueError(r.tag)
            rects.append([*(int(r.get(k,"0")) for k in ("x","y","width","height")),int(r.get("fill")[1:],16)])
        if len(rects)<=4096 and sum(len(r[5]) for r in rects if len(r)==7)<=16384:
            if len(self.drawings)>=3:
                del self.drawings[next(iter(self.drawings))]
            self.drawings[blob]=(rects,split)
        return rects,split

    async def frame(self,g):
        result=await self.call("poll")
        if result["scene"]!=self.state["scene"]:
            raise RuntimeError("unexpected scene replacement")
        rects,split=self.decode(result["svg"])
        if self.desktop:
            frames=[dict(id="desktop",title="LispM",visible=True,x=0,y=0,z=1,
                         width=self.width,height=self.height,focused=split is None)]
            if split is not None:
                x,y,w,h=rects[split][:4]
                frames.append(dict(id="dialog",title="LispM",visible=True,x=x,y=y,
                                   width=w,height=h,z=2,focused=True))
            if frames!=getattr(self,"frames",None):
                await sync_frames(self.svc.control,"viewer",frames)
                self.frames=frames
            if split is not None:
                return [g,rects[:split],rects[split:]]
        return [g,rects]
    async def call(self,op,**params):
        return await self.svc.control.call(LDS,"scene."+op,dict(surface="desktop",**params),timeout_ms=1500)

async def run(desktop=True,check=None):
    c=Control()
    c.desktop=desktop
    c.svc=Retained(workers=True)
    pool=tempfile.TemporaryDirectory()
    c.svc.hub.broker.pool=create_pool(pool.name)
    c.cl=bridge=None
    try:
        await c.svc.start()
        if desktop and not check and not os.getenv("LDS_TEST"):
            c.profile=Profile(Path.home()/"Library/Application Support/LispM/NativeFoundation",
                              "--reset-native" in sys.argv)
            if "--picture" in sys.argv:
                i=sys.argv.index("--picture")
                path=Path(sys.argv[i+1]).resolve(strict=True)
                if not path.is_file() or path.suffix.lower() not in (".jpg",".jpeg",".png") or path.stat().st_size>32*1024*1024:
                    raise ValueError("expected PNG or JPEG up to 32 MiB")
                c.profile.value.update(picture=str(path),mode=sys.argv[i+2])
            elif "--no-picture" in sys.argv:
                c.profile.value.update(picture="",mode="fill")
            if c.profile.value:
                c.profile.validate(dict({"size":[1024,720],"places":[]},**c.profile.value))
            if "--picture" in sys.argv or "--no-picture" in sys.argv:
                c.profile.value.pop("version",None)
        await c.start_owner()
        if check:
            await check(c,desktop)
            return
        await supervise(c,desktop)
    finally:
        await stop_child(c.cl)
        await c.svc.close()
        pool.cleanup()
        if c.profile: c.profile.close()

async def supervise(c,desktop,program=None):
    if program is None:
        program=HERE.parents[2]/"LispM.app/Contents/MacOS/LispM" if desktop and (HERE.parents[2]/"REVISION").exists() else HERE/"build/bridge"
    failures=[]
    while True:
        code=await present(c,desktop,program)
        if code==0: return
        if code==7: raise SystemExit(7)
        now=time.monotonic()
        failures=[t for t in failures if now-t<60]
        if (code>0 and code!=9) or not desktop or c.quit or len(failures)>=3:
            raise RuntimeError(f"NS exit {code}")
        failures.append(now)
        print(f"Bridge lost ({code}), restarting",file=sys.stderr)
        if c.generation:
            await c.resync()
        c.serial=c.generation=0
        c.frames=None
        c.cutoff=time.clock_gettime_ns(time.CLOCK_MONOTONIC)
        await a.sleep(.1*len(failures))

class DesktopWindows:
    """Mirror the intersection of LDS application frames and retained scenes."""
    def __init__(self,control):
        self.c=control
        self.art,self.zoom,self.chrome={},{},{}
        self.visible,self.tabs=[],[]
        self.signature=self.active=self.capture=self.modal=None
        self.menu=self.popup=False
        self.background=False
        self.highlight=0
        self.new_base=None
        self.listed=[]
        self.prior_ids=set()
        self.last=0

    async def call(self,method,**kw):
        return await self.c.svc.control.call(LDS,method,dict(display="frames-apps",**kw),timeout_ms=750)

    async def dispatch_to(self,r,op,x=0,y=0):
        event=dict(kind="key" if op=="key" else "command",nativeWindow=r["id"],
                   incarnation=r["incarnation"],phase=op,x=x,y=y)
        await self.call("input.dispatch",event=event)

    async def configure(self,r,**args):
        await self.call("surface.configure",surface=r["id"],incarnation=r["incarnation"],**args)
        if "width" in args and hasattr(self.c,"resized"):
            self.c.resized(r,args["width"],args["height"])

    def fit(self,x,y,w,h):
        w=min(max(210,w),self.c.width-6)
        h=min(max(110,h),self.c.height-69)
        return dict(x=max(0,min(x,self.c.width-w-6)),y=max(20,min(y,self.c.height-h-49)),width=w,height=h)

    async def activate(self,r):
        if self.modal and self.modal["id"]!=r["id"]: return
        if not r["activeSpace"]:
            if r["workspace"] not in self.c.synced_space[1]: return
            drawing=await self.c.dispatch("visit",r["workspace"],0)
            self.c.state=await self.c.call("install",blob=self.c.packed(drawing))
            self.c.last_drawing=drawing
            if self.c.profile: await self.c.save()
            else: await self.c.workspace(r["workspace"],list(self.c.synced_space[1]))
            self.new_base=await self.c.frame(self.c.generation)
        self.background=False
        if r["minimized"] or r["shaded"] or not r.get("mapped",True):
            await self.configure(r,visible=True,minimized=False,shaded=False)
        await self.dispatch_to(r,"focus")

    def choices(self):
        if self.menu=="windows":
            return [(("✓ " if r["focused"] else "")+r["title"]+
                     ("  ·  minimized" if r["minimized"] else "  ·  rolled up" if r["shaded"] else "")+
                     ("  ·  W"+str(r["workspace"]) if not r["activeSpace"] else ""),r)
                    for r in self.listed]
        return self.commands(self.active) if self.active else []

    async def choose(self,i):
        items=self.choices()
        self.menu=False
        if 0<=i<len(items):
            target=items[i][1]
            if isinstance(target,dict): await self.activate(target)
            elif self.active: await self.action(self.active,target)

    async def refresh(self):
        rows=(await self.call("surface.list"))["surfaces"]
        prefs=getattr(self.c,"prefs",{})
        self.prefs=prefs
        if prefs.get("remember"):
            for row in rows:
                binding=self.c.owners.get(row["id"])
                if binding and binding[1]==1 and (row["id"],row["incarnation"]) not in self.zoom:
                    self.c.placement[binding[0].row["id"]]=[row[k] for k in ("x","y","width","height")]
        self.c.last_windows={r["id"]:r.copy() for r in rows if r["id"]!="root"}
        self.listed=sorted((r for r in rows if r["id"] not in ("root","desktop") and not r["parent"]),
                           key=lambda r:(r["title"].casefold(),r["id"]))
        requested=getattr(self.c,"activate_key",None)
        if requested and not self.modal:
            for item in self.listed:
                pair=self.c.owners.get(item["id"])
                if pair and pair[0].row["id"]==requested:
                    self.c.activate_key=None
                    await self.activate(item)
                    return await self.refresh()
            if requested not in self.c.running: self.c.activate_key=None
        rows=[r for r in rows if r["id"] not in ("root","desktop") and r["activeSpace"]]
        ids={r["id"] for r in rows}
        if ids-self.prior_ids: self.background=False
        self.prior_ids=ids
        live={(r["id"],r["incarnation"]) for r in rows}
        self.art={k:v for k,v in self.art.items() if k in live}
        self.zoom={k:v for k,v in self.zoom.items() if k[0] in self.c.last_windows}
        self.visible=[]
        self.shelf=[]
        for r in rows:
            if r["minimized"]:
                self.shelf.append(r)
            if not r["visible"]: continue
            key=(r["id"],r["incarnation"])
            box=self.fit(*(r[k] for k in ("x","y","width","height")))
            if any(r[k]!=v for k,v in box.items()):
                await self.configure(r,**box)
                r.update(box)
            prev=self.art.get(key)
            args=dict(surface=r["id"])
            if prev: args.update(scene=prev[0],revision=prev[1])
            try:
                result=await self.c.svc.control.call(LDS,"scene.poll",args,timeout_ms=750)
                if "svg" in result:
                    ops,_=self.c.decode(result["svg"])
                    self.art[key]=(result["scene"],result["revision"],ops)
            except (IPCError,ValueError,ET.ParseError): continue
            if key in self.art: self.visible.append(r)
        self.visible.sort(key=lambda r:bool(r["parent"]))
        self.active=next((r for r in reversed(self.visible) if r["focused"]),None)
        self.modal=next((r for r in reversed(self.visible) if r["parent"]),None)
        top=self.modal or (self.visible[-1] if self.visible else None)
        if self.background and not self.modal: self.active=top=None
        if top and (self.modal or not self.active or top["z"]>self.active["z"]) and top!=self.active:
            await self.dispatch_to(top,"focus")
            self.active=top
        if self.menu and not self.choices(): self.menu=False
        if self.capture and not any(r["incarnation"]==self.capture[0]["incarnation"] and r["id"]==self.capture[0]["id"] for r in self.visible):
            self.capture=None
        signature=(prefs.get("revision"),self.background,self.highlight,self.listed,rows,[v[:2] for v in self.art.values()],self.menu,self.c.width,self.c.height)
        changed=signature!=self.signature
        self.signature=signature
        return changed

    def commands(self,r):
        owner=getattr(self.c,"owners",{}).get(r["id"])
        items=[("Zoom","zoom"),("Roll Down" if r["shaded"] else "WindowShade","shade"),("Minimize","min"),("Close","close")]
        if owner and owner[0].menu_label and not r["parent"] and not r["shaded"]:
            items.insert(0,(owner[0].menu_label,"menu"))
        return items

    async def compose(self,base):
        ops=list(base[1])
        tint={"Slate":0x526374,"Pine":0x426562}.get(self.prefs.get("background"))
        if tint and ops and ops[0][4]==0x666699: ops[0]=ops[0][:4]+[tint]
        split=next((i for i,r in enumerate(ops) if r==[0,0,1,0,0]),len(ops))
        front=ops[split:]
        self.popup=bool(front or len(base)>2)
        ops=ops[:split]
        def label(x,y,width,name):
            ops.append([x,y,12,max(1,width),0,name,"start"])
        for r in self.visible:
            x,y,w,h=(r[k] for k in ("x","y","width","height"))
            key=(w+6,(23 if r["shaded"] else h+25)*(1 if r==self.active else -1))
            if key not in self.chrome:
                raw=await self.c.exchange(("chrome %d %d\n"%key).encode())
                if len(self.chrome)>=64: self.chrome.clear()
                self.chrome[key]=self.c.decode(pack(raw.decode().strip()))[0]
            ops.extend([[x+a,y+b,*rest] for a,b,*rest in self.chrome[key]])
            tw=min(w-66,16+8*len(r["title"]))
            tx=x+(w+6-tw)//2
            ops.append([tx,y+3,tw,17,0xdddddd])
            ops.append([x+(w+6)//2,y+15,12,tw-6,0 if r==self.active else 0x666666,r["title"],"middle"])
            if r["shaded"]: continue
            ox,oy=x+3,y+22
            for a,b,c,d,color,*tail in self.art[r["id"],r["incarnation"]][2]:
                if tail:
                    if 0<=a<w and c<=b<=h-2:
                        ops.append([ox+a,oy+b,c,min(d or w,w-a),color,*tail])
                else:
                    l,t=max(0,a),max(0,b)
                    if l<min(w,a+c) and t<min(h,b+d):
                        ops.append([ox+l,oy+t,min(w,a+c)-l,min(h,b+d)-t,color])
            ops.append([x+w-10,y+h+9,13,13,0xcccccc])
            for i in range(3):
                for j in range(4+i*3):
                    ops.append([x+w-j,y+h+17-i*3+j,1,1,0x555555])
        self.tabs=[]
        if self.shelf:
            step=min(145,(self.c.width-126)//len(self.shelf))
            for i,r in enumerate(self.shelf):
                left=124+i*step
                self.tabs.append((left,left+step,r))
                ops.append([left,self.c.height-22,step-1,20,0xdddddd])
                label(left+2,self.c.height-7,step-4,r["title"])
        if self.c.width>390 and self.listed:
            label(160,14,130,(self.active["title"]+" ▾") if self.active else "Desktop")
            if self.c.width>=485: label(300,14,81,"Window ▾")
            if self.menu:
                items=self.choices()
                left=152 if self.menu=="app" else min(292,self.c.width-206)
                self.menu_left=left
                count=min(len(items),max(1,(self.c.height-48)//21))
                self.first=max(0,min(self.highlight-count+1,len(items)-count))
                ops.append([left,20,204,count*21+4,0])
                ops.append([left+1,21,202,count*21+2,0xeeeeee])
                for i,(name,_) in enumerate(items[self.first:self.first+count]):
                    selected=i+self.first==self.highlight
                    if selected: ops.append([left+1,22+i*21,202,21,0x333399])
                    ops.append([left+10,36+i*21,12,186,0xffffff if selected else 0,name,"start"])
        return [base[0],ops+front,*base[2:]]

    async def action(self,r,op):
        if op=="menu": await self.dispatch_to(r,"menu")
        elif op=="shade": await self.configure(r,shaded=not r["shaded"])
        elif op=="close": await self.dispatch_to(r,"close")
        elif op=="min": await self.configure(r,minimized=True)
        elif op=="zoom":
            k=(r["id"],r["incarnation"])
            if k in self.zoom: box=self.fit(*self.zoom.pop(k))
            else:
                self.zoom[k]=tuple(r[f] for f in ("x","y","width","height"))
                box=self.fit(0,20,8192,8192)
            await self.configure(r,shaded=False,**box)

    async def route(self,line):
        op,g,x,y,n,t=line.split()
        g,x,y,n,t=map(int,(g,x,y,n,t))
        if op in ("size","origin"): return False
        if g!=self.c.generation or n<=self.last or not 0<=time.clock_gettime_ns(time.CLOCK_MONOTONIC)-t<=750000000:
            return True
        self.last=n
        if self.popup: return op=="char"
        if self.menu:
            if op=="down":
                left=152 if self.menu=="app" else min(292,self.c.width-206)
                if left<=x<left+204 and 21<=y<self.c.height-24:
                    await self.choose(getattr(self,"first",0)+(y-21)//21)
                else: self.menu=False
            elif op in ("key","scroll"):
                if op=="key" and x==36: await self.choose(self.highlight)
                elif op=="scroll" or x in (125,126):
                    self.highlight=(self.highlight+(x if op=="scroll" else 1 if x==125 else -1))%max(1,len(self.choices()))
                else: self.menu=False
            elif op=="cancel": self.menu=False
            return True
        if op=="key" and x==48 and y==2 and self.listed and not self.modal:
            self.menu="windows"
            self.highlight=0
            self.first=0
            return True
        if op in ("key","char","scroll","cancel"):
            if op=="cancel": self.capture=None
            if self.active:
                if self.active["shaded"] and op!="cancel": return True
                await self.dispatch_to(self.active,op,x,y)
                return True
            return op=="char"
        if self.capture and op in ("drag","up"):
            r,mode,sx,sy=self.capture
            if op=="up": self.capture=None
            dx,dy=x-sx,y-sy
            if mode=="body": await self.dispatch_to(r,op,x-r["x"]-3,y-r["y"]-22)
            elif mode=="move":
                box=self.fit(r["x"]+dx,r["y"]+dy,r["width"],r["height"])
                await self.configure(r,x=box["x"],y=box["y"])
            elif mode=="resize":
                await self.configure(r,**self.fit(r["x"],r["y"],r["width"]+dx,r["height"]+dy))
            return True
        if op not in ("down","double","context"): return False
        if y<20:
            if self.active and self.c.width>390 and 152<=x<292:
                self.menu="app"
                self.first=self.highlight=0
                return True
            if self.listed and self.c.width>=485 and 292<=x<382 and not self.modal:
                self.menu="windows"
                self.first=self.highlight=0
                return True
            return False
        if y>=self.c.height-24:
            for l,u,r in self.tabs:
                if l<=x<u:
                    await self.activate(r)
                    return True
            return False
        for r in reversed(self.visible):
            if self.modal and r!=self.modal: continue
            a,b=x-r["x"],y-r["y"]
            w,h=r["width"]+6,23 if r["shaded"] else r["height"]+25
            if not (0<=a<w and 0<=b<h): continue
            self.background=False
            await self.dispatch_to(r,"focus")
            mode="body"
            if b<22:
                mode="consume"
                if a<21: await self.action(r,"close")
                elif a>=w-19: await self.action(r,"zoom")
                elif a>=w-38 or (op=="double" and self.prefs.get("shade",True)): await self.action(r,"shade")
                else: mode="move"
            elif a>=w-16 and b>=h-16: mode="resize"
            else: await self.dispatch_to(r,"down" if op=="double" else op,a-3,b-22)
            if op!="context": self.capture=(r,mode,x,y)
            return True
        if self.modal: return True
        if self.active: await self.dispatch_to(self.active,"cancel")
        self.background=True
        self.active=None
        return False
async def present(c,desktop,program):
    size=c.profile.value.get("size",[1024,720]) if c.profile else []
    if c.profile: size=size+c.profile.value.get("origin",[])
    bridge=await a.create_subprocess_exec(str(program),
            *(["--desktop",*map(str,size)] if desktop else []),stdin=-1,stdout=-1,env=c.environment())
    try:
        seq=0
        windows=DesktopWindows(c)
        base=None
        refresh=0
        minute=int(time.time()/60)
        while True:
            try: line=await a.wait_for(bridge.stdout.readline(),.02 if getattr(c,"owners",None) else .5)
            except a.TimeoutError: line=None
            if line==b"": break
            if (desktop and c.generation and getattr(c,"synced_space",None)
                    and c.svc.hub.children["lds"].returncode is None and time.monotonic()>=refresh):
                try:
                    if await windows.refresh() and base and not (line and line.startswith(b"size ")):
                        if windows.new_base:
                            base,windows.new_base=windows.new_base,None
                        update=await windows.compose(base)
                        seq+=1
                        await a.wait_for(send_frame(bridge.stdin,update,seq),2)
                except IPCError: pass
                except (a.TimeoutError,ConnectionError): return 9
                refresh=time.monotonic()+(.018 if getattr(c,"owners",None) else .15)
            if desktop and c.generation and c.cl.returncode is not None:
                packet=await c.recover_owner()
            elif desktop and c.generation and c.svc.hub.children["lds"].returncode is not None:
                await c.resync(restart=True)
                c.cutoff=time.clock_gettime_ns(time.CLOCK_MONOTONIC)
                packet=await c.frame(c.generation)
            elif line:
                try:
                    if desktop and line.startswith(b"quit ") and getattr(c,"gen1",False):
                        if c.request_quit(): break
                        refresh=0
                        continue
                    if desktop and base and await windows.route(line.decode()):
                        refresh=0
                        windows.signature=None
                        continue
                    packet=await c.native(line.decode())
                except IPCError:
                    refresh=0
                    continue
                except (BrokenPipeError,ConnectionResetError):
                    if not desktop or not c.generation: raise
                    packet=await c.recover_owner()
            elif desktop and c.generation and minute!=int(time.time()/60):
                minute=int(time.time()/60)
                packet=await c.handle(f"tick {c.generation} 0 0")
            else: continue
            if c.quit: break
            if packet:
                if desktop:
                    base=packet
                    await windows.refresh()
                    if windows.new_base:
                        base,windows.new_base=windows.new_base,None
                    packet=await windows.compose(base)
                seq+=1
                try:
                    await a.wait_for(send_frame(bridge.stdin,packet,seq),2)
                except a.TimeoutError:
                    return 9
                except (BrokenPipeError,ConnectionResetError):
                    break
        if c.quit: bridge.stdin.close()
        code=await a.wait_for(bridge.wait(),5)
        return code
    finally:
        await stop_child(bridge)

if __name__=="__main__":
    os.environ.pop("LDS_TEST",None)
    a.run(run())
