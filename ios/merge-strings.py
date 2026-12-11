#!/usr/bin/env python3
"""merge-strings.py SHIPPED FORK [ENGLISH]: brings the fork's translations into the UTF-8 .strings file SHIPPED
(one "KEY" = "value"; entry per line, as NeoFreeBird writes them). A fork entry is used when SHIPPED lacks the key, or
when SHIPPED only has the English fallback for it (the value ENGLISH has) and the fork has a real translation.
SHIPPED's own translations are never changed."""
import re
import sys

ENTRY = re.compile(r'^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;')


def entries(text):
    return {m.group(1): m.group(2) for m in map(ENTRY.match, text.splitlines()) if m}


shipped_path, fork_path = sys.argv[1:3]
english = entries(open(sys.argv[3], encoding='utf-8').read()) if len(sys.argv) > 3 else {}
lines = open(shipped_path, encoding='utf-8').read().splitlines()
have = entries('\n'.join(lines))
fork = entries(open(fork_path, encoding='utf-8').read())
changed = 0
for i, line in enumerate(lines):
    m = ENTRY.match(line)
    if m and m.group(1) in fork and m.group(1) in english and m.group(2) == english[m.group(1)] \
            and fork[m.group(1)] != english[m.group(1)]:
        lines[i] = f'"{m.group(1)}" = "{fork[m.group(1)]}";'
        changed += 1
added = [f'"{k}" = "{v}";' for k, v in fork.items() if k not in have]
if changed or added:
    open(shipped_path, 'w', encoding='utf-8').write('\n'.join(lines + added) + '\n')
