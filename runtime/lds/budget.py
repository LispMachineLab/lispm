# SPDX-License-Identifier: AGPL-3.0-or-later
"""Shared macOS scheduler slots, scoped to a private supervisor directory."""
import fcntl
from pathlib import Path


def create_pool(root):
    pool = Path(root) / "slots"
    pool.mkdir(mode=0o700)
    for i in range(8):
        (pool / str(i)).touch(mode=0o600)
    return str(pool)


def sample(pool):
    occupied = []
    for i in range(8):
        with open(Path(pool) / str(i), "r+b") as slot:
            try:
                fcntl.flock(slot, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                occupied.append(i)
    return occupied
