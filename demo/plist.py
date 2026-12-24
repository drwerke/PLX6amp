#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""Writes the Info.plist of the demonstration variant from the app's one.  plist.py IN OUT"""
import sys

with open(sys.argv[1], encoding="utf-8") as f:
    text = f.read()
for old, new in (
        ("<string>org.example.plx6amp</string>", "<string>org.example.plx6amp.demo</string>"),
        ("<key>CFBundleDisplayName</key><string>@NAME@</string>", "<key>CFBundleDisplayName</key><string>PLX6amp Demo</string>"),
        ("<key>LSRequiresIPhoneOS</key><true/>",
         "<key>LSRequiresIPhoneOS</key><true/>\n\t<key>UIStatusBarHidden</key><true/>")):
    if text.count(old) != 1:
        sys.exit("app/Info.plist changed, update demo/plist.py: " + old)
    text = text.replace(old, new)
with open(sys.argv[2], "w", encoding="utf-8") as f:
    f.write(text)
