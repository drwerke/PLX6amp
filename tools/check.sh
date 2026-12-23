#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
# Checks of the package:  check.sh FOLDER.app TOOLCHAIN_PREFIX/ NAME OSSL(3 or 1.1.1)
APP=$1; B=$2; BIN="$APP/$3"; R=0
echo "== architectures"; "$B"lipo -info "$BIN"
for a in armv7 armv7s; do
    echo "== $a: minimum version"; "$B"otool -arch $a -l "$BIN" | grep -A2 LC_VERSION_MIN_IPHONEOS | grep -E 'version|sdk'
    "$B"otool -arch $a -l "$BIN" | grep -A2 LC_VERSION_MIN_IPHONEOS | grep -q 'version 6.0' || { echo "minos is not 6.0"; R=1; }
    echo "== $a: symbols iOS 6 does not have"
    "$B"nm -arch $a -u "$BIN" | grep -E '^_(clock_gettime|clock_gettime_nsec_np|getentropy|memset_pattern[0-9]+|__memmove_chk_darwin|openat|fdopendir|utimensat|timingsafe_bcmp|os_unfair_lock_lock|_?os_log.*|CCRandomGenerateBytes|SecTrustCopyKey|dispatch_block_create|NSURLSession.*)$' && { R=1; } || echo "none of the list"
done
echo "== resources"
for f in cacert.pem Icon.png Default.png Default@2x.png Default-568h@2x.png LICENSE LICENSE-EXCEPTION THIRD_PARTY.md en.lproj/Localizable.strings it.lproj/Localizable.strings fr.lproj/Localizable.strings es.lproj/Localizable.strings de.lproj/Localizable.strings; do
    [ -s "$APP/$f" ] || { echo "missing $f"; R=1; }
done
echo "== TLS library and its licence text"
grep -a -q "OpenSSL $4[.a-z]" "$BIN" || { echo "the binary does not contain OpenSSL $4"; R=1; }
if [ "$4" = 3 ]; then want='^## OpenSSL 3\.5'; other='^## OpenSSL 1\.1\.1'; else want='^## OpenSSL 1\.1\.1'; other='^## OpenSSL 3\.5'; fi
if grep -q "$want" "$APP/THIRD_PARTY.md" && ! grep -q "$other" "$APP/THIRD_PARTY.md"; then echo "OpenSSL $4: matching"
else echo "THIRD_PARTY.md does not match OpenSSL $4"; R=1; fi
echo "== linked libraries"; "$B"otool -arch armv7 -L "$BIN" | tail -n +2 | sed 's/ (.*//'
echo "== signature and entitlements"; "$B"ldid -e "$BIN" | grep -A1 -E 'application-identifier|keychain' | grep -E 'key|string'; "$B"ldid -h "$BIN" 2>/dev/null | grep -m2 -E 'Identifier|CDHash'
echo "== Info.plist"; python3 -I -c '
import plistlib,sys
d=plistlib.load(open(sys.argv[1],"rb"))
for k in ("CFBundleIdentifier","CFBundleExecutable","MinimumOSVersion","UIBackgroundModes","UIDeviceFamily"): print(k,d[k])
assert d["CFBundleIdentifier"]=="org.example.plx6amp" and d["MinimumOSVersion"]=="6.0" and d["UIBackgroundModes"]==["audio"]
' "$APP/Info.plist" || R=1
[ $R = 0 ] && echo "CHECKS PASSED" || echo "CHECKS FAILED"
exit $R
