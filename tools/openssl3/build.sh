#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
# Builds static OpenSSL 3.5 LTS for iOS 6 (armv7 + armv7s) on Linux.
#   ./build.sh [plx|full]     plx (default): what a TLS client needs; full: also DTLS, SRTP, OCSP
# TC: folder with linux/iphone (Theos toolchain) and iPhoneOS9.3.sdk. JOBS: parallel processes (default 4).
# OUT_ROOT: where out/ and work/ go (default: this folder). Result: out/<profile>/{include,lib/libssl.a,lib/libcrypto.a}
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
PROFILE="${1:-plx}"; JOBS="${JOBS:-4}"
TC="$(cd "${TC:-$ROOT/../../toolchain}" && pwd)"
B="$TC/linux/iphone/bin"
# the compiler command line ends up in the binary (buildinf.h): pass compiler and SDK without absolute paths
export IOS6_SDK=../sdk PATH="$B:$PATH" SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1796135136}"
SDKDIR="${SDK:-$TC/iPhoneOS9.3.sdk}"
. "$ROOT/common.sh"
fetch_source

OUT="${OUT_ROOT:-$ROOT}/out/$PROFILE"; WORK="${OUT_ROOT:-$ROOT}/work/$PROFILE"
rm -rf "$OUT" "$WORK"; mkdir -p "$OUT/lib" "$WORK"; ln -s "$SDKDIR" "$WORK/sdk"
for a in armv7 armv7s; do
    mkdir "$WORK/$a"; tar xzf "$TAR" -C "$WORK/$a" --strip-components=1
    ( cd "$WORK/$a"
      for p in "$ROOT"/patches/*.patch; do [ -f "$p" ] && patch -p1 < "$p"; done
      # --prefix and --openssldir do not exist: no path of this computer may end up in the binary
      CC=clang AR=llvm-ar RANLIB=true ./Configure --config="$ROOT/90-ios6.conf" "ios6-$a" \
          --prefix=/nonexistent --openssldir=/nonexistent/ssl "${COMMON[@]}" "${EXTRA[@]}" -DBROKEN_CLANG_ATOMICS > configure.log
      # the Apple linker only reads a Darwin-style archive index
      make -j"$JOBS" build_libs ARFLAGS="--format=darwin rcs" > build.log 2>&1 || { tail -40 build.log; exit 1; }
    )
done
for l in libssl libcrypto; do "$B/lipo" -create "$WORK/armv7/$l.a" "$WORK/armv7s/$l.a" -output "$OUT/lib/$l.a"; done
cp -r "$WORK/armv7/include" "$OUT/include"
diff -r "$WORK/armv7/include" "$WORK/armv7s/include" > /dev/null || echo "WARNING: armv7 and armv7s headers differ"
echo "Ready: $OUT"
