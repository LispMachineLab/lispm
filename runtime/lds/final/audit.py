# SPDX-License-Identifier: AGPL-3.0-or-later
"""Static local require and blocking-call inventory. Dynamic loads need manual review."""
import re, json, subprocess
from pathlib import Path
root=Path(__file__).resolve().parents[3]
files=[root/f for f in subprocess.check_output(["git","ls-files","*.el"],cwd=root,text=True).splitlines() if "/test/" not in f]
libs={p.stem:p for p in files}
data={}
for name,p in libs.items():
    text=p.read_text(errors="replace")
    data[name]=dict(path=str(p.relative_to(root)),requires=sorted(set(re.findall(r"\(require\s+'([\w-]+)",text))),
        blocking=[i for i,l in enumerate(text.splitlines(),1) if re.search(r"\((?:call-process|process-file|shell-command|accept-process-output|sleep-for|read-event|sit-for)\b",l)])
for name,row in data.items():
    seen=set()
    todo=list(row["requires"])
    while todo:
        dep=todo.pop()
        if dep in seen or dep not in data: continue
        seen.add(dep)
        todo.extend(data[dep]["requires"])
    row["transitive_local"]=sorted(seen)
print(json.dumps(data,indent=1,sort_keys=True))
