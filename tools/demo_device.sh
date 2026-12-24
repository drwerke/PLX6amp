#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
# The demonstration variant on a jailbroken device with AppSync Unified (the app you use every day is not touched).
#   tools/demo_device.sh install root@ADDRESS    (first: make demo DEMO_URL=http://ADDRESS:PORT and make tools)
#   tools/demo_device.sh fetch   root@ADDRESS    copies the pictures of the last tour into build/demo/shots-DATE
# To remove it afterwards: hold its icon on the Home screen and tap the cross.
WHAT=$1; HOST=$2
case "$WHAT" in install|fetch) ;; *) WHAT= ;; esac
[ -n "$WHAT" ] && [ -n "$HOST" ] || { echo "usage: $0 install|fetch root@DEVICE_ADDRESS"; exit 2; }
cd "$(dirname "$0")/.." || exit 1
if [ "$WHAT" = install ]; then
    [ -f build/demo/PLX6ampDemo.ipa ] && [ -x build/lginstall ] || { echo "package missing: make demo DEMO_URL=... tools"; exit 1; }
fi
DIR=$(mktemp -d) || exit 1
OPTS="-o HostKeyAlgorithms=+ssh-rsa -o KexAlgorithms=+diffie-hellman-group14-sha1,diffie-hellman-group1-sha1 -o ControlPath=$DIR/c"
# closes the shared connection, which also removes its socket, then the now empty folder
trap 'ssh $OPTS -O exit "$HOST" 2>/dev/null; rmdir "$DIR"' EXIT
ssh $OPTS -o ControlMaster=yes -o ControlPersist=yes -o ConnectTimeout=15 -fN "$HOST" || { echo "connection failed"; exit 1; }
if [ "$WHAT" = install ]; then
    scp -q -O $OPTS build/demo/PLX6ampDemo.ipa build/lginstall "$HOST:/var/tmp/" || { echo "copy failed"; exit 1; }
    ssh $OPTS "$HOST" 'cd /var/tmp && mv PLX6ampDemo.ipa /var/mobile/Media/PLX6ampDemo.ipa &&
chown mobile:mobile /var/mobile/Media/PLX6ampDemo.ipa && chmod 755 lginstall && killall PLX6ampDemo 2>/dev/null
./lginstall /var/mobile/Media/PLX6ampDemo.ipa; R=$?; rm -f /var/mobile/Media/PLX6ampDemo.ipa /var/tmp/lginstall; exit $R'
    exit $?
fi
BOX=$(ssh $OPTS "$HOST" 'for d in /var/mobile/Applications/*/PLX6ampDemo.app; do [ -d "$d" ] && dirname "$d" && break; done')
[ -n "$BOX" ] || { echo "PLX6amp Demo is not installed"; exit 1; }
STATE=$(ssh $OPTS "$HOST" "cat '$BOX/Documents/tour.done' 2>/dev/null")
[ -n "$STATE" ] || { echo "the tour has not finished: wait for its message on the device"; exit 1; }
OUT=build/demo/shots-$(date +%Y%m%d-%H%M%S)
mkdir -p "$OUT" || exit 1
scp -q -O $OPTS "$HOST:$BOX/Documents/*" "$OUT/" || { echo "copy failed"; exit 1; }
echo "tour: $STATE"
grep -E 'FAILED|TIMEOUT' "$OUT/tour.log"
echo "pictures in $OUT"
