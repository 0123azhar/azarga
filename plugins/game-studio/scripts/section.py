#!/usr/bin/env python3
"""Print one markdown section (heading match, case-insensitive) or the heading outline. Usage: section <file.md> ["heading text"]"""
import re
import sys

if len(sys.argv) < 2:
    sys.exit("usage: section <file.md> [heading]")
try:
    lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
except OSError as e:
    sys.exit(f"section: {e}")
heads, fence = [], None  # '# comment' lines inside ``` / ~~~ code fences are not headings
for i, ln in enumerate(lines):
    if f := re.match(r" {0,3}(```|~~~)", ln):
        fence = None if fence == f.group(1) else fence or f.group(1)
    elif not fence and (m := re.match(r"(#{1,6})\s+(.*)", ln)):
        heads.append((i, len(m.group(1)), m.group(2)))
if len(sys.argv) == 2:
    print("\n".join(f"{'  ' * (lvl - 1)}{txt}  (L{i + 1})" for i, lvl, txt in heads) or "no headings")
    sys.exit(0)
want = sys.argv[2].lower()
for n, (i, lvl, txt) in enumerate(heads):
    if want in txt.lower():
        end = next((j for j, l2, _ in heads[n + 1:] if l2 <= lvl), len(lines))
        print("\n".join(lines[i:end]).rstrip())
        sys.exit(0)
sys.exit(f"section: no heading matching '{sys.argv[2]}' (run without heading for outline)")
