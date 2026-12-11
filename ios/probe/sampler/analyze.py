#!/usr/bin/env python3
"""analyze.py SAMPLE.txt APPDIR [from_ms to_ms]: main-thread time per image (inclusive / self) and, for the injected
dylibs, per function (inclusive), from PikoSampler's output. Symbols from the dylibs in APPDIR/Frameworks."""
import sys, collections, subprocess, os
path, app = sys.argv[1], sys.argv[2]
lo, hi = (int(sys.argv[3]), int(sys.argv[4])) if len(sys.argv) > 4 else (0, 10**9)
imgs, samples = {}, []
for l in open(path, errors='ignore'):
    if l.startswith('I '):
        _, i, p = l.rstrip('\n').split(' ', 2); imgs[i] = p
    elif l.startswith('T '):
        parts = l.split(); t = int(parts[1])
        samples.append((t, [f.split(':') for f in parts[2:] if ':' in f]))
ts = [t for t, _ in samples]
print(f'{len(samples)} samples, {min(ts)}..{max(ts)} ms; window {lo}..{hi}')
win = [(t, fr) for t, fr in samples if lo <= t < hi]
n = len(win); dt = (max(t for t, _ in win) - min(t for t, _ in win)) / max(n, 1)
short = lambda i: os.path.basename(imgs.get(i, '?'))
inc, slf = collections.Counter(), collections.Counter()
for t, fr in win:
    if not fr: continue
    slf[short(fr[0][0])] += 1
    for name in {short(i) for i, _ in fr}: inc[name] += 1
print(f'~{dt:.1f} ms per sample. image: inclusive ms (self ms)')
for name, c in inc.most_common(18): print(f'  {name:60s} {c*dt:7.0f} ({slf[name]*dt:5.0f})')
inj = ('BHTwitter.dylib', 'Piko.dylib', 'zxPluginsInject.dylib', 'CallessKit.dylib')
addrs = collections.defaultdict(set)
for t, fr in win:
    for i, o in fr:
        if short(i) in inj: addrs[short(i)].add(o)
sym = {}
for lib, offs in addrs.items():
    offs = sorted(offs)
    out = subprocess.run(['llvm-symbolizer', '--obj', os.path.join(app, 'Frameworks', lib), '--functions=linkage', '--no-inlines', '--output-style=GNU'],
                         input='\n'.join('0x' + o for o in offs), capture_output=True, text=True).stdout.split('\n')
    for k, o in enumerate(offs): sym[(lib, o)] = out[2 * k] if 2 * k < len(out) else '?'
fn = collections.Counter()
for t, fr in win:
    for key in {(short(i), sym.get((short(i), o), '?')) for i, o in fr if short(i) in inj}: fn[key] += 1
print('injected dylib functions: inclusive ms')
for (lib, f), c in fn.most_common(30): print(f'  {c*dt:6.0f}  {lib}: {f[:110]}')
