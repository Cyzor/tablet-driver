#!/usr/bin/env python3
"""List links in the app's tracked Markdown that point at a TabletKit file
that no longer exists, so a move inside TabletKit shows up at release time.

Offline: checks each github.com/Cyzor/TabletKit/blob|tree/<ref>/<path> link
against the TabletKit submodule's own git data (origin/<ref> for a branch).
Fetch TabletKit first for an up-to-date answer. Exits 1 when a link is dead.

Usage: tools/release/kit-link-check.py
"""
import os
import re
import subprocess
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
KIT = os.path.join(ROOT, 'TabletKit')
LINK = re.compile(
    r'github\.com/Cyzor/TabletKit/(blob|tree)/([^/\s)]+)/([^\s)#>"\'`]+)')


def git(*args, cwd=ROOT):
    return subprocess.run(['git', '-C', cwd, *args],
                          capture_output=True, text=True)


def exists(ref, path):
    # A branch resolves on origin only: a stale local branch of the same name
    # would vouch for paths that are gone. Tags and hashes resolve as given.
    remote = f'origin/{ref}'
    known = git('rev-parse', '-q', '--verify', remote, cwd=KIT).returncode == 0
    rev = remote if known else ref
    return git('cat-file', '-e', f'{rev}:{path}', cwd=KIT).returncode == 0


files = git('ls-files', '*.md').stdout.split()
dead = []
for name in files:
    with open(os.path.join(ROOT, name), errors='replace') as f:
        for number, line in enumerate(f, 1):
            for _, ref, path in LINK.findall(line):
                if not exists(ref, path.rstrip('/.,;:')):
                    dead.append(f'{name}:{number}: {ref}/{path}')

for entry in dead:
    print(f'kit-link-check: dead link {entry}')
if dead:
    print(f'kit-link-check: WARNING {len(dead)} dead TabletKit links')
    sys.exit(1)
print('kit-link-check: all TabletKit links resolve')
