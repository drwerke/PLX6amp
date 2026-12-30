#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""Looks for personal data in the files to be published and in the built app.

Usage: check_private.py [FOLDER.app]
Searches home paths, the name of the current user and of this computer, private IPv4 addresses and e-mail addresses.
The names are read from the running system, so that nothing personal is written in this script.
"""
import getpass, os, re, socket, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SKIP_DIRS = {'.git', 'build', 'toolchain', '__pycache__'}
# third-party texts carry their authors' addresses on purpose
THIRD_PARTY = ('LICENSE', 'THIRD_PARTY.md', 'third_party/', 'cacert.pem')

patterns = [('home path', re.compile(rb'/home/[a-z_]|/Users/[A-Za-z]'))]
for what, value in (('user name', getpass.getuser()), ('computer name', socket.gethostname().split('.')[0])):
    if len(value) > 2 and value not in ('root', 'mobile', 'user', 'localhost', 'debian', 'ubuntu'):
        patterns.append((what, re.compile(re.escape(value.encode()), re.I)))
ADDRESS = ('private address', re.compile(rb'(?<![\d.])(?:192\.168|172\.(?:1[6-9]|2\d|3[01])|10\.\d{1,3})\.\d{1,3}\.\d{1,3}(?![\d.])'))
MAIL = ('e-mail address', re.compile(rb'[A-Za-z0-9._%+-]{2,}@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}'))


def scan(base, path, found):
    name = os.path.relpath(path, base)
    with open(path, 'rb') as f:
        data = f.read()
    active = list(patterns)
    if not any(t in name for t in THIRD_PARTY):
        if not name.startswith('tests/'):          # the tests use made-up addresses
            active.append(ADDRESS)
        if not name.endswith('.png'):
            active.append(MAIL)
    for what, rx in active:
        m = rx.search(data)
        if m and not (what == 'e-mail address' and m.group().endswith((b'.png', b'@2x', b'@openssl.org', b'@cryptsoft.com'))):
            found.append('%s: %s: %r' % (name, what, data[m.start():m.start() + 60]))


def main():
    found = []
    bases = [ROOT] + [os.path.abspath(a) for a in sys.argv[1:]]
    for base in bases:
        for d, dirs, files in os.walk(base):
            dirs[:] = [x for x in dirs if x not in SKIP_DIRS]
            for f in files:
                if f == '.git':             # in a git worktree it is a file that points to the repository
                    continue
                scan(base, os.path.join(d, f), found)
    for line in found:
        print(line)
    print('personal data: %d finding(s)' % len(found) if found else 'personal data: none found')
    return 1 if found else 0


if __name__ == '__main__':
    sys.exit(main())
