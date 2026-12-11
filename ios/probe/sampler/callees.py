#!/usr/bin/env python3
"""callees.py SAMPLE.txt APPDIR LIB FUNC-substring: inclusive ms of what FUNC calls (image:function one level down)."""
import sys, collections, subprocess, os
path, app, lib, needle = sys.argv[1:5]
imgs, samples = {}, []
for l in open(path, errors='ignore'):
    if l.startswith('I '): _, i, p = l.rstrip('\n').split(' ', 2); imgs[i] = os.path.basename(p)
    elif l.startswith('T '): parts = l.split(); samples.append([f.split(':') for f in parts[2:] if ':' in f])
dt = 9000 / max(len(samples), 1)
cache = {}
def sym(i, o):
    name = imgs.get(i, '?')
    if (name, o) in cache: return cache[(name, o)]
    p = os.path.join(app, 'Frameworks', name)
    r = name + ':' + o
    if os.path.exists(p):
        out = subprocess.run(['llvm-symbolizer', '--obj', p, '--functions=linkage', '--no-inlines', '--output-style=GNU', '0x' + o], capture_output=True, text=True).stdout.split('\n')
        r = name + ': ' + out[0][:100]
    cache[(name, o)] = r
    return r
c = collections.Counter(); total = 0
for fr in samples:
    for k, (i, o) in enumerate(fr):
        if imgs.get(i) == lib and needle in sym(i, o):
            total += 1
            c[sym(*fr[k - 1]) if k > 0 else '(top)'] += 1
            break
print(f'{lib} {needle}: {total*dt:.0f} ms')
for s, n in c.most_common(14): print(f'  {n*dt:6.0f}  {s}')
