#!/usr/bin/env python3
"""compare.py <work dir> <replay REPLAY_OUT dir>: the Android harness result against the iPhone's."""
import json,sys,collections
J, OUT = sys.argv[1], sys.argv[2]; man={m['stem']:m for m in json.load(open(J+'/manifest.json'))}
EMO={'africa':'🌍','europe non-eu':'🌍','europe':'🌍','americas':'🌎','latin america':'🌎','north america':'🌎'}
def region_emoji(k): return EMO.get(k, '🌏' if k in ('asia','south asia','southeast asia','central asia','north asia','west asia','east asia','oceania') else '🌐')
res={}; cur=None
for l in open(J+'/result.txt',encoding='utf-8'):
    f=l.rstrip('\n').split('\t')
    if f[0]=='C': cur=res.setdefault(f[1],{'hid':set(),'fx':{},'h':{}})
    elif f[0]=='X': cur['hid']={x for x in f[1].split(',') if x}
    elif f[0]=='F': cur['fx']=json.loads(f[1]) if f[1] else {}
    elif f[0]=='H':
        flag=None if f[3]=='null' else f[3]; kind=None if f[4]=='null' else f[4]
        cur['h'][f[1]]=flag or (region_emoji(kind) if kind else None)
def users(v,acc):
    if isinstance(v,dict):
        c=v.get('core')
        if v.get('__typename')=='User' and isinstance(c,dict) and 'screen_name' in c: acc[c['screen_name']].add(c.get('name',''))
        for x in v.values(): users(x,acc)
    elif isinstance(v,list):
        for x in v: users(x,acc)
hid=logs=0; fl_ok=fl_bad=0; fl_none=0; bad=[]; marks=collections.Counter(); removed=0
for s,m in man.items():
    r=res[s]; removed+=len(m['removed'])
    if r['hid']==set(m['removed']): hid+=1
    else: bad.append(('HIDDEN',s,sorted(r['hid']^set(m['removed']))[:3]))
    al=[x[0] for x in r['fx'].get('logs',[])]
    if al==m['logs']: logs+=1
    else: bad.append(('LOGS',s,al,m['logs']))
    try: a=json.load(open(f'{J}/bodies/{s}.body')); b=json.load(open(f'{OUT}/{s}.out'))
    except Exception: continue
    ua=collections.defaultdict(set); ub=collections.defaultdict(set); users(a,ua); users(b,ub)
    for sn in ub:
        exp=r['h'].get(sn)
        for o in ub[sn]-{''}:
            ins=[i for i in ua[sn] if i and (o==i or o.startswith(i+' '))]
            base=max(ins,key=len) if ins else None
            got=None if base is None or o==base else o[len(base):].strip()
            if got==exp: 
                if exp: fl_ok+=1; marks[exp]+=1
                else: fl_none+=1
            else: fl_bad+=1; bad.append(('FLAG',s,sn,got,exp))
print(f'hidden sets equal {hid}/{len(man)} ({removed} entries); hidden-log equal {logs}/{len(man)}')
print(f'names: mark equal {fl_ok}, both unmarked {fl_none}, differ {fl_bad}; marks {marks.most_common(10)}')
for x in bad[:10]: print(x)
sys.exit(1 if bad else 0)
