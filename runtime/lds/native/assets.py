# SPDX-License-Identifier: AGPL-3.0-or-later
"""Compile original pixel artwork to inert numeric tuples for SBCL."""
from pathlib import Path
import xml.etree.ElementTree as ET
import re

base = Path(__file__).resolve().parents[3] / "desktop/icons/os9"
with open("build/art.lisp","w") as out:
    print("(in-package :lispm.native)",file=out)
    for name,asset in (("home","hard-disk-32"),("trash","trash-32")):
        print(f"(defparameter *{name}* '(",file=out)
        for r in ET.parse(base/(asset+".svg")).getroot():
            if r.tag!="{http://www.w3.org/2000/svg}rect" or not re.fullmatch("#[0-9a-fA-F]{6}",r.get("fill")):
                raise ValueError(asset)
            print("(",*(int(r.get(k,"0")) for k in ("x","y","width","height")),int(r.get("fill")[1:],16),")",file=out)
        print("))",file=out)
