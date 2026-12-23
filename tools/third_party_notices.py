#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""THIRD_PARTY.md for one package: leaves out the table row and the section of the OpenSSL version that is not linked.

Usage: third_party_notices.py 3|1.1.1 THIRD_PARTY.md OUTPUT
"""
import sys

other = {'3': 'OpenSSL 1.1.1', '1.1.1': 'OpenSSL 3.5'}[sys.argv[1]]
out, skip, fenced, dropped = [], False, False, 0
with open(sys.argv[2], encoding='utf-8') as f:
    for line in f:
        if line.startswith('```'):
            fenced = not fenced
        elif not fenced and line.startswith('## '):     # licence texts may contain "#": only headings outside them
            skip = line.startswith('## ' + other)
            dropped += skip
        if line.startswith('| ' + other):
            dropped += 1
        elif not skip:
            out.append(line)
if dropped != 2:
    sys.exit('%s: expected one table row and one section for %s' % (sys.argv[2], other))
with open(sys.argv[3], 'w', encoding='utf-8') as f:
    f.write(''.join(out))
