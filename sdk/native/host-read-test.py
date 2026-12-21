# SPDX-License-Identifier: AGPL-3.0-or-later
"""Read-only macOS integration checks. Never print file names or clipboard text."""
from pathlib import Path
import sys,os,asyncio,pwd,tempfile
from types import SimpleNamespace
sys.path.insert(0,str(Path(__file__).resolve().parent))
with tempfile.TemporaryDirectory() as tmp:
    os.environ['LISPM_APP_HOME']=tmp
    from host import Services
    async def check():
        home=Path(pwd.getpwuid(os.getuid()).pw_dir).resolve(strict=True)
        owner=SimpleNamespace(row={'support':tmp},c=SimpleNamespace(document_root=home),grants={'files','clipboard'})
        svc=Services(owner)
        for name in ('','Documents','Downloads','Desktop'):
            try:
                result=await svc.invoke('files.page',[name,'0'])
                print('PASS',name or 'Home','first page',len(result.splitlines())-1)
            except (ValueError,OSError) as exc:
                print('BLOCKED',name or 'Home',type(exc).__name__)
        try:
            await svc.invoke('clipboard.paste',[])
            print('PASS system clipboard read request (content discarded)')
        except (OSError,ValueError) as exc:
            print('BLOCKED clipboard',type(exc).__name__)
    asyncio.run(check())
