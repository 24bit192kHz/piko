#!/usr/bin/env python3
"""prepare.py <piko-capture dir> <replay REPLAY_OUT dir> <work dir>

Turns a dev-build capture (the iPhone's input bodies, its config and screen per request,
the store at launch and every country it learned) into the line manifest the Android
harness reads, plus manifest.json (what the iPhone removed and logged) for compare.py.
Refuses captures whose replay output is not hash-equal to the phone's result."""
import json, os, shutil, sys


def fnv(b):
    h = 0xcbf29ce484222325
    for x in b:
        h = ((h ^ x) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
    return '%016x' % h


def ids(v, acc):
    if isinstance(v, dict):
        for k in ('entryId', 'entry_id'):
            if isinstance(v.get(k), str):
                acc.add(v[k])
        for x in v.values():
            ids(x, acc)
    elif isinstance(v, list):
        for x in v:
            ids(x, acc)


def handles(v, acc):
    if isinstance(v, dict):
        c = v.get('core')
        if v.get('__typename') == 'User' and isinstance(c, dict) and 'screen_name' in c:
            acc.add(c['screen_name'])
        for x in v.values():
            handles(x, acc)
    elif isinstance(v, list):
        for x in v:
            handles(x, acc)


def screen(op, variables):
    """The screen the iOS request names (core/src/request.rs): kind, handle, user id, focal post."""
    try:
        m = json.loads(variables) if variables else {}
    except ValueError:
        m = {}
    m = m if isinstance(m, dict) else {}

    def num(keys):
        for k in keys:
            try:
                if int(m.get(k)) > 0:
                    return int(m[k])
            except (TypeError, ValueError):
                pass
        return 0

    def text(keys):
        return next((m[k].lstrip('@').lower() for k in keys if isinstance(m.get(k), str)), '')

    if op.startswith('Bookmark') and op.endswith('Timeline'):
        return 1, '', 0, 0
    if op in ('ConversationTimeline', 'TweetDetail', 'TweetDetailTimeline'):
        return 0, '', 0, num(['focalTweetId', 'focal_tweet_id', 'tweetId', 'tweet_id', 'rest_id', 'id'])
    if ((op.startswith('Profile') and op.endswith('Timeline')) or op.startswith('UserTweets')
            or op in ('UserProfileHighlightsTimeline', 'UserMedia', 'UserHighlightsTweets', 'Likes')):
        uid, h = num(['userId', 'user_id', 'rest_id', 'userRestId', 'id']), text(['screen_name', 'screenName', 'screenname'])
        if uid or h:
            return 2, h, uid, 0
    return 0, '', 0, 0


def main(cap, out, work):
    os.makedirs(work + '/bodies', exist_ok=True)
    shutil.copytree(cap + '/store-at-launch', work + '/store', dirs_exist_ok=True)
    puts = sorted((json.loads(l) for l in open(cap + '/store-puts.jsonl')), key=lambda p: p['t'])
    pi, man = 0, []
    with open(work + '/manifest.txt', 'w') as f:
        for name in sorted(n for n in os.listdir(cap) if n.endswith('.json')):
            stem = name[:-5]
            meta = json.load(open(f'{cap}/{name}'))
            body = open(f'{cap}/{stem}.body', 'rb').read()
            res = open(f'{out}/{stem}.out', 'rb').read()
            if fnv(res) != meta['hash']:
                sys.exit(f'{stem}: replay output differs from the phone; run replay first')
            shutil.copy(f'{cap}/{stem}.body', f'{work}/bodies/{stem}.body')
            cfg = meta['config'] if isinstance(meta['config'], str) else json.dumps(meta['config'])
            f.write(f'C\t{stem}\nG\t{cfg}\n')
            while pi < len(puts) and puts[pi]['t'] < meta['t']:
                p = puts[pi]
                f.write(f"P\t{p['handle']}\t{p['country']}\t{1 if p['accurate'] else 0}\n")
                pi += 1
            op = meta['url'].split('?')[0].rsplit('/', 1)[1]
            f.write('S\t%d\t%s\t%d\t%d\n' % screen(op, meta.get('variables')))
            a, b, hs = set(), set(), set()
            try:
                ja = json.loads(body)
                ids(ja, a)
                ids(json.loads(res), b)
                handles(ja, hs)
            except ValueError:
                pass
            f.writelines(f'I\t{i}\n' for i in sorted(a))
            f.writelines(f'H\t{h}\n' for h in sorted(hs))
            f.write('E\n')
            logs = json.load(open(f'{out}/{stem}.fx')).get('logs', []) if os.path.exists(f'{out}/{stem}.fx') else []
            man.append({'stem': stem, 'removed': sorted(a - b), 'logs': [l[0] for l in logs]})
    json.dump(man, open(work + '/manifest.json', 'w'))
    print(f'{len(man)} responses, {sum(len(m["removed"]) for m in man)} removed by the phone')


if __name__ == '__main__':
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
