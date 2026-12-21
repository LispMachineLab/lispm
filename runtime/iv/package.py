from pathlib import Path
import zipfile,hashlib,subprocess,os,sys
root=Path(__file__).resolve().parents[2]
def git(*a):return subprocess.check_output(['git',*a],cwd=root)
prefix='LispM-IV/'
results=prefix+'runtime/launch/release/'
before='0c11a3a5ce3f2e6dd565304c4606b0e41c8c5614'
assert not git('diff','HEAD')
assert all(n == ".gitignore" or n.startswith(('runtime/ipc/','runtime/desktop/','runtime/lds/','runtime/iv/','RMR Monitor.command','PHASE-III.md','install-phase3.sh','runtime/kernel/','runtime/launch/','desktop/lisp/lispm-desktop','builtin/finder/lispm-finder.el','PHASE-IV.md','Start LispM.command','install-phase4.sh')) for n in git('diff','--name-only',before,'HEAD').decode().splitlines())
path=Path('LispM-RMR-IV-Final-arm64.zip')
assert not path.exists()
git('archive','--format=zip','--prefix='+prefix,'-o',str(path.resolve()),'HEAD')
with zipfile.ZipFile(path,'a',compression=zipfile.ZIP_DEFLATED) as z:
 z.writestr(results+'kernel-rmr.mbox',git('format-patch','--stdout','--binary',before+'..HEAD'))
 z.writestr(results+'REVISION',git('rev-parse','HEAD'))
 import time
 image=zipfile.ZipInfo(prefix+'runtime/kernel/build/lispm-kernel',time.localtime()[:6])
 image.external_attr=0o100755 << 16
 z.writestr(image,(root/'runtime/kernel/build/lispm-kernel').read_bytes(),compress_type=zipfile.ZIP_DEFLATED)
 monitor='runtime/iv/Monitor.lapp/Contents/Monitor'
 z.write(root/monitor,prefix+monitor)
 for f in ['COPYING' ,'CREDITS']:
  z.write('/opt/homebrew/opt/sbcl/share/doc/sbcl/'+f,results+'SBCL-'+f)
 z.writestr(results+'phase4.mbox',git('format-patch','--stdout','--binary','ed4d45cfd4884459b9b222d089e4e94183bd9da7..HEAD'))
 z.writestr(prefix+'START-HERE.txt','LispM RMR IV engineering review for macOS arm64. Native acceptance pending. Read runtime/lds/closure/ACCEPTANCE.md first. From this folder run sh install-phase4.sh and open Start LispM.command in the new installation. See PHASE-IV.md for limitations.\n')
 files=[x for x in z.namelist() if not x.endswith('/')]
 assert not any('__pycache__' in f or f.endswith(('.elc','.pyc')) or '/next/' in f for f in files)
 sums=''.join(hashlib.sha256(z.read(f)).hexdigest()+'  '+f[len(prefix):]+'\n' for f in sorted(files))
 z.writestr(results+'SHA256SUMS',sums)
with zipfile.ZipFile(path) as z: assert z.testzip() is None
print(len(files),path.stat().st_size,hashlib.sha256(path.read_bytes()).hexdigest())
