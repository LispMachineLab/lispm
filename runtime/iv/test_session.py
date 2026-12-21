# SPDX-License-Identifier: AGPL-3.0-or-later
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from session import observe


class Watchdog(unittest.TestCase):
    def test_resume(self):
        with tempfile.TemporaryDirectory() as root, patch.dict(os.environ,LISPM_APP_HOME=root):
            command=[sys.executable,"-c", """
import os,time
p=os.environ["LISPM_IV_PULSE"]
os.utime(p)
time.sleep(.55)
os.utime(p)
time.sleep(.12)
raise SystemExit(7)
"""]
            self.assertEqual(observe(command,.03,1,.25),7)
            records=(Path(root)/"Logs/session-iv.jsonl").read_text().splitlines()
            self.assertEqual([json.loads(r)["state"] for r in records],
                             ["starting","responsive","unresponsive","responsive","exited"])


if __name__=="__main__":
    unittest.main()
