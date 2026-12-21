# SPDX-License-Identifier: AGPL-3.0-or-later
"""Single-writer desktop preferences. Never deserialize executable Lisp."""
import fcntl
import json
import os
import tempfile
import uuid

class Profile:
    def __init__(self, root, reset=False):
        root.mkdir(mode=0o700, parents=True, exist_ok=True)
        if root.is_symlink() or root.stat().st_uid!=os.getuid() or root.stat().st_mode & 0o077:
            raise ValueError("unsafe desktop profile")
        self.path=root/"desktop.json"
        self.lock=open(os.open(root/"lock",os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600),"r+")
        fcntl.flock(self.lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        self.value={}
        if self.path.is_symlink():
            raise ValueError("profile symlink")
        if self.path.exists():
            try:
                if self.path.stat().st_size>4096 or reset:
                    raise ValueError()
                data=json.loads(self.path.read_bytes())
                if not isinstance(data,dict) or type(data.get("version"))!=int:
                    raise ValueError()
                if data["version"]!=1:
                    raise RuntimeError("unsupported profile schema")
                self.value=self.validate(data)
            except (TypeError,ValueError,KeyError,RecursionError):
                self.path.rename(root/("previous-"+uuid.uuid4().hex+".json"))

    @staticmethod
    def validate(data):
        size=data["size"]
        places=data["places"]
        if (type(size)!=list or len(size)!=2 or any(type(i)!=int for i in size)
                or not 120<=size[0]<=8192 or not 60<=size[1]<=8192
                or type(places)!=list or len(places) not in (0,4)
                or any(type(i)!=int or not -8193<=i<=8193 for i in places)):
            raise ValueError()
        current,count=data.get("workspace",[1,1])
        if type(current)!=int or type(count)!=int or not 1<=current<=count<=8:
            raise ValueError()
        spaces=data.get("spaces",[[i,places if i==current else []] for i in range(1,count+1)])
        next_id=data.get("next_id",count+1)
        if (type(spaces)!=list or len(spaces)!=count or type(next_id)!=int
                or not 1<next_id<2**53):
            raise ValueError()
        seen=set()
        for entry in spaces:
            if type(entry)!=list or len(entry)!=2: raise ValueError()
            key,coords=entry
            if (type(key)!=int or not 0<key<next_id or key in seen or type(coords)!=list
                    or len(coords) not in (0,4) or any(type(i)!=int or abs(i)>8193 for i in coords)):
                raise ValueError()
            seen.add(key)
        if places!=spaces[current-1][1]: raise ValueError()
        collapsed=data.get("collapsed",0)
        if type(collapsed)!=int or collapsed not in (0,1): raise ValueError()
        origin=data.get("origin",[])
        if (type(origin)!=list or len(origin) not in (0,2)
                or any(type(i)!=int or abs(i)>65536 for i in origin)):
            raise ValueError()
        picture=data.get("picture","")
        mode=data.get("mode","fill")
        if (not isinstance(picture,str) or len(picture.encode())>1024 or "\0" in picture
                or (picture and not os.path.isabs(picture)) or mode not in ("fill","fit","center","tile")):
            raise ValueError()
        return dict(version=1,collapsed=collapsed,origin=origin,spaces=spaces,next_id=next_id,size=size,places=places,workspace=[current,count],picture=picture,mode=mode)

    def commit(self,size,current,next_id,spaces,origin=None,collapsed=0):
        data=self.validate(dict(self.value,collapsed=collapsed,origin=self.value.get("origin",[]) if origin is None else origin,size=size,places=spaces[current-1][1],workspace=[current,len(spaces)],spaces=spaces,next_id=next_id))
        if data==self.value: return
        fd,path=tempfile.mkstemp(dir=self.path.parent)
        try:
            with os.fdopen(fd,"w") as stream:
                json.dump(data,stream,ensure_ascii=False)
                stream.flush()
                os.fsync(fd)
            os.replace(path,self.path)
            self.value=data
        finally:
            if os.path.exists(path): os.unlink(path)

    def close(self):
        self.lock.close()
