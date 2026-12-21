# SPDX-License-Identifier: AGPL-3.0-or-later
import asyncio as a
import json
import socket
import unittest
from router import Router


class Sessions(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.router=Router()
        self.watch=a.create_task(self.router.supervise())
        self.ends=[]
        self.tasks=[]
        for i in (1,2):
            x,y=socket.socketpair()
            self.ends.append(await a.open_connection(sock=x))
            self.tasks.append(a.create_task(self.router.serve(i,"app.test"+str(i),
                                *await a.open_connection(sock=y,limit=4096))))
        for i in range(2):
            await self.receive(i,"online")

    async def asyncTearDown(self):
        for _,w in self.ends:
            w.close()
        await a.gather(*self.tasks)
        self.router.stopping=True
        self.watch.cancel()
        await a.gather(self.watch,return_exceptions=True)

    def send(self,i,rid,value=5,op="wait"):
        self.ends[i][1].write((json.dumps(dict(op=op,id=rid,value=value))+"\n").encode())

    async def receive(self,i,state):
        while True:
            row=json.loads(await a.wait_for(self.ends[i][0].readline(),6))
            if row["state"] not in ("starting","stats","offline") or row["state"]==state:
                self.assertEqual(row["state"],state,row)
                return row

    async def test_owner(self):
        self.send(0,1,2000)
        self.send(1,1,100)
        await a.sleep(.05)
        self.send(0,1,op="cancel")
        await self.receive(0,"cancelled")
        await self.receive(1,"success")

    async def test_pressure(self):
        self.send(0,1,op="exec")
        await self.receive(0,"invalid")
        for i in range(1,18):
            self.send(0,i,2000)
        await self.receive(0,"saturated")
        self.send(0,1)
        await self.receive(0,"duplicate")
        self.send(1,1,op="echo")
        await self.receive(1,"success")

    async def test_restart(self):
        for i in range(4):
            self.send(0,i+1,5000)
            await a.sleep(.05)
            self.assertTrue(self.router.pending)
            self.router.proc.kill()
            await self.receive(0,"lost")
            await self.receive(0,"online" if i<3 else "circuit-open")
            self.assertFalse(self.router.pending)

    async def test_disconnect(self):
        self.send(0,1,1000)
        self.ends[0][1].close()
        await self.tasks[0]
        self.send(1,1)
        await self.receive(1,"success")
        self.assertFalse(self.router.pending)


if __name__=="__main__":
    unittest.main(verbosity=2)
