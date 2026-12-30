"""make_patchset.py <apple mounts dir> <our mounts dir> <out dir>
Builds the release patch set: everything that turns Apple's iPadOS 26.6.1 (iPad8,1, 23G83) images into this port's.
Mount dirs hold root/ os/ app/ (Apple: 094-95433-089, 094-95499-091, 094-96441-093; ours: image/ipados26.6.1_{system,cryptex_os,
cryptex_app}.dmg), all read-only with owners on. Run from the project folder.

Out:
  manifest.tsv   vol  op  path  mode  owner  apple_sha256  our_sha256  payload     (one line per change)
     op P = rewrite an existing Apple file in place (payload = bsdiff patch, applied with macOS /usr/bin/bspatch)
     op N = new file in the image (payload = the file); D = new folder; owner is set on the iPad (noowners write on the Mac)
  overlay.tar    files that go onto the system volume after the image (the fixes of batches 56-88 that are not Apple paths,
                 and 17's VirtualAudio), with their owners; existing Apple paths among those fixes are P lines instead.
  payload/       the patches and new files
Checks: no Apple path is missing in ours, no type change, owners/modes of every changed Apple path are Apple's.
"""
import os, sys, stat, hashlib, subprocess, tarfile, io
from concurrent.futures import ThreadPoolExecutor
A, O, OUT = sys.argv[1:4]
BSDIFF = os.path.abspath('patchset/bsdiff')
def sha(p):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for b in iter(lambda: f.read(1 << 22), b''): h.update(b)
    return h.hexdigest()
def same(a, b):
    with open(a, 'rb') as fa, open(b, 'rb') as fb:
        while True:
            x, y = fa.read(1 << 22), fb.read(1 << 22)
            if x != y: return False
            if not x: return True
def walk(root):
    r = {}
    for d, ds, fs in os.walk(root):
        for n in ds + fs:
            p = os.path.join(d, n); rel = '/' + os.path.relpath(p, root)
            if rel == '/.fseventsd' or rel.startswith('/.fseventsd/'): continue
            r[rel] = os.lstat(p)
    return r
def kind(st): return 'f' if stat.S_ISREG(st.st_mode) else 'd' if stat.S_ISDIR(st.st_mode) else 'l' if stat.S_ISLNK(st.st_mode) else '?'
def own(st): return '%d:%d' % (st.st_uid, st.st_gid)
rows, jobs, problems = [], [], []
os.makedirs(OUT + '/payload', exist_ok=True)
for vol in ('root', 'os', 'app'):
    a, o = walk(A + '/' + vol), walk(O + '/' + vol)
    miss = sorted(set(a) - set(o))
    if miss: problems.append((vol, 'Apple paths missing in ours', len(miss), miss[:3]))
    n = 0
    for p in sorted(o):
        so = o[p]; ko = kind(so)
        if p not in a:
            if ko == 'd': rows.append([vol, 'D', p, '%o' % stat.S_IMODE(so.st_mode), '0:0', '-', '-', '-'])
            elif ko == 'f':
                n += 1; pl = '%s/N%04d' % (vol, n); os.makedirs(os.path.dirname(OUT + '/payload/' + pl), exist_ok=True)
                subprocess.run(['cp', O + '/' + vol + p, OUT + '/payload/' + pl], check=True)
                rows.append([vol, 'N', p, '%o' % stat.S_IMODE(so.st_mode), '0:0', '-', sha(O + '/' + vol + p), pl])
            else: problems.append((vol, 'new non-file', p))
            continue
        sa = a[p]
        if kind(sa) != ko: problems.append((vol, 'type change', p)); continue
        if ko == 'l':
            if os.readlink(A + '/' + vol + p) != os.readlink(O + '/' + vol + p): problems.append((vol, 'symlink change', p))
            continue
        if ko != 'f': 
            if stat.S_IMODE(sa.st_mode) != stat.S_IMODE(so.st_mode) or own(sa) != own(so): problems.append((vol, 'folder meta', p))
            continue
        if sa.st_size == so.st_size and sa.st_mtime == so.st_mtime: continue
        if sa.st_size == so.st_size and same(A + '/' + vol + p, O + '/' + vol + p): continue
        if stat.S_IMODE(sa.st_mode) != stat.S_IMODE(so.st_mode) or own(sa) != own(so): problems.append((vol, 'file meta', p, oct(sa.st_mode), oct(so.st_mode)))
        n += 1; jobs.append((vol, p, A + '/' + vol + p, O + '/' + vol + p, '%s/P%04d.bsd' % (vol, n), '%o' % stat.S_IMODE(sa.st_mode), own(sa)))
    print(vol, 'paths', len(o), 'patches so far', len(jobs), 'rows', len(rows), flush=True)
# the fixes installed after the images (fresh.tar of batches 56-65, CommCenter of batch 67, bbspoof of 87, wallpaper metallib of 88)
VA = '/Library/Audio/Plug-Ins/HAL/VirtualAudio.plugin'
ov = {}
FT = tarfile.open('run/fresh61/fresh.tar')
for m in FT:
    if m.isfile(): ov['/' + m.name[2:]] = (FT.extractfile(m).read(), m.mode, m.uid, m.gid)
    elif m.isdir(): ov.setdefault('/' + m.name[2:], None)
for src, dst, mode in (('modemfix/bbspoof/out/CommCenter', '/System/Library/Frameworks/CoreTelephony.framework/Support/CommCenter', 0o755),
                       ('modemfix/bbspoof2/out/bbspoof.dylib', '/usr/lib/bbspoof.dylib', 0o755),
                       ('fp16fix/mercuryfix/default.metallib', '/System/Library/ExtensionKit/Extensions/MercuryPosterExtension.appex/default.metallib', 0o644)):
    ov[dst] = (open(src, 'rb').read(), mode, 0, 0)
T = tarfile.open(OUT + '/overlay.tar', 'w', format=tarfile.USTAR_FORMAT); ntar = 0
aroot = A + '/root'
for p in sorted(ov):
    v = ov[p]
    if v is None:
        i = tarfile.TarInfo('.' + p); i.type = tarfile.DIRTYPE; i.mode = 0o755; i.uname = i.gname = 'root'; i.gname = 'wheel'; T.addfile(i); continue
    b, mode, uid, gid = v
    ap = aroot + p
    if not p.startswith(VA + '/') and os.path.isfile(ap) and not os.path.islink(ap):
        st = os.lstat(ap)
        if stat.S_IMODE(st.st_mode) != mode or (st.st_uid, st.st_gid) != (uid, gid): problems.append(('overlay', 'meta differs from Apple', p, oct(st.st_mode), oct(mode), uid))
        tmp = OUT + '/tmp_' + hashlib.sha1(p.encode()).hexdigest(); open(tmp, 'wb').write(b)
        jobs = [j for j in jobs if not (j[0] == 'root' and j[1] == p)]   # the overlay version wins over the image's
        jobs.append(('root', p, ap, tmp, 'root/F%s.bsd' % hashlib.sha1(p.encode()).hexdigest()[:12], '%o' % stat.S_IMODE(st.st_mode), own(st)))
    else:
        i = tarfile.TarInfo('.' + p); i.size = len(b); i.mode = mode; i.mtime = 1786579200; i.uid, i.gid = uid, gid
        if uid == 0: i.uname, i.gname = 'root', 'wheel'
        T.addfile(i, io.BytesIO(b)); ntar += 1
T.close()
print('overlay.tar files', ntar, 'patch jobs', len(jobs), flush=True)
if problems:
    for x in problems[:40]: print('PROBLEM', x)
    sys.exit('problems: %d' % len(problems))
def mk(j):
    vol, p, src, dst, pl, mode, ow = j
    os.makedirs(os.path.dirname(OUT + '/payload/' + pl), exist_ok=True)
    subprocess.run([BSDIFF, src, dst, OUT + '/payload/' + pl], check=True)
    return [vol, 'P', p, mode, ow, sha(src), sha(dst), pl]
big = sorted(jobs, key=lambda j: -os.path.getsize(j[3]))
with ThreadPoolExecutor(3) as e:   # the work is in bsdiff processes
    done = 0
    for r in e.map(mk, big):
        rows.append(r); done += 1
        if done % 200 == 0: print('patched', done, '/', len(big), flush=True)
for f in os.listdir(OUT):
    if f.startswith('tmp_'): os.remove(OUT + '/' + f)
rows.sort(key=lambda r: (('root', 'os', 'app').index(r[0]), r[2]))
with open(OUT + '/manifest.tsv', 'w') as f:
    for r in rows: f.write('\t'.join(r) + '\n')
subprocess.run([sys.executable, '-I', os.path.dirname(os.path.abspath(__file__)) + '/mark_hardlinks.py', A, OUT], check=True)
tot = sum(os.path.getsize(os.path.join(d, x)) for d, _, fs in os.walk(OUT + '/payload') for x in fs)
print('DONE rows', len(rows), 'payload %.1f MB' % (tot / 1e6), 'overlay.tar %.1f MB' % (os.path.getsize(OUT + '/overlay.tar') / 1e6))
