#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Legacygram contributors
# Copyright (C) 2026 PLX6amp contributors
# Modified on 2026-12-23 for PLX6amp: shortened and adapted from Legacygram's ios/tools/phone_install.sh.
# Installs build/PLX6amp.ipa as a user app on a jailbroken device with AppSync Unified.
# Usage: tools/phone_install.sh root@ADDRESS     (first: make ipa tools)
[ -n "$1" ] || { echo "usage: $0 root@DEVICE_ADDRESS"; exit 2; }
cd "$(dirname "$0")/.." || exit 1
[ -f build/PLX6amp.ipa ] && [ -x build/lginstall ] || { echo "package missing: make ipa tools"; exit 1; }
DIR=$(mktemp -d) || exit 1
OPTS="-o HostKeyAlgorithms=+ssh-rsa -o KexAlgorithms=+diffie-hellman-group14-sha1,diffie-hellman-group1-sha1 -o ControlPath=$DIR/c"
trap 'ssh $OPTS -O exit "$1" 2>/dev/null; rm -rf "$DIR"' EXIT
ssh $OPTS -o ControlMaster=yes -o ControlPersist=yes -o ConnectTimeout=15 -fN "$1" || { echo "connection failed"; exit 1; }
scp -q -O $OPTS build/PLX6amp.ipa build/lginstall "$1:/var/tmp/" || { echo "copy failed"; exit 1; }
ssh $OPTS "$1" 'cd /var/tmp && mv PLX6amp.ipa /var/mobile/Media/PLX6amp.ipa && chown mobile:mobile /var/mobile/Media/PLX6amp.ipa && chmod 755 lginstall &&
killall PLX6amp 2>/dev/null; ./lginstall /var/mobile/Media/PLX6amp.ipa; R=$?; rm -f /var/mobile/Media/PLX6amp.ipa /var/tmp/lginstall; exit $R'
