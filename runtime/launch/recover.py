#!/usr/bin/env python3
"""Reconstruct v3 task metadata after shutdown. Never evaluate or replay payloads."""
# SPDX-License-Identifier: AGPL-3.0-or-later
import argparse, json
from pathlib import Path

def reconstruct(path):
    tasks={}
    skipped=0
    for part in (Path(str(path)+".1"),path):
        if not part.is_file():
            continue
        with part.open(errors="replace") as stream:
            for line in stream:
                try:
                    version,when,pid,epoch,rid,owner,gen,job,parent,cost,status,app,kind,priority,retries,links=line.split(maxsplit=15)
                    if version!="3" or not line.endswith("\n"):
                        raise ValueError
                    key=(int(pid),int(epoch),int(rid))
                    pending=[] if links.strip()=="NIL" else list(map(int,links.strip().strip("()").split()))
                    if status=="ACCEPTED" or key not in tasks:
                        tasks[key]=dict(pid=int(pid),epoch=int(epoch),request=int(rid),owner=int(owner),
                                        generation=int(gen),application=app,job=job,workload=kind,
                                        parent=None if parent=="NIL" else int(parent),
                                        unresolved_at_start=pending,priority=int(priority),cost=int(cost),
                                        retries=int(retries),partial=status!="ACCEPTED")
                    tasks[key].update(at=int(when),status=status)
                except (TypeError,ValueError):
                    skipped+=1
    for (pid,epoch,_),row in tasks.items():
        if row["status"]=="ACCEPTED":
            row["status"]="interrupted" if row["job"] in ("ECHO","READ-FILE-RANGE","SEARCH-FILES") else "ambiguous"
        row["dependencies"]={str(i):tasks.get((pid,epoch,i),{}).get("status","unknown")
                             for i in row["unresolved_at_start"]}
    return dict(skipped=skipped,tasks=list(tasks.values()))

if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("audit",type=Path)
    args=parser.parse_args()
    if not args.audit.is_file():
        parser.error("audit not found")
    print(json.dumps(reconstruct(args.audit),indent=2))
