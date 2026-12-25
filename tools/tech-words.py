#!/usr/bin/env python3
"""Writes the technical words of a source tree, most used first: those the general word list lacks.

usage: python3 -I tools/tech-words.py <repo> Models/words.txt > candidates.txt
"""
import collections
import pathlib
import re
import sys

repo, general = pathlib.Path(sys.argv[1]), set(pathlib.Path(sys.argv[2]).read_text().split())
forms = collections.defaultdict(collections.Counter)
for path in repo.rglob("*"):
    if path.suffix not in {".md", ".py", ".toml"} or path.is_symlink() or not path.is_file():
        continue
    text = re.sub(r"https?://\S+|\S+@\S+|[A-Za-z0-9+/=]{25,}", " ", path.read_text(errors="ignore"))
    for word in re.findall(r"(?<![A-Za-z])[A-Za-z]{4,20}(?![A-Za-z])", text):
        forms[word.lower()][word] += 1

found = [(sum(c.values()), low, c) for low, c in forms.items() if low not in general]
for total, low, counts in sorted(found, key=lambda f: (-f[0], f[1]))[:600]:
    if total >= 3:
        # the lower-case form if it is at all common, else the usual capitals (FastAPI, OpenAI)
        print(low if counts[low] * 4 >= total else counts.most_common(1)[0][0])
