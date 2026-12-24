#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Legacygram contributors
# Copyright (C) 2026 PLX6amp contributors
# Modified on 2026-12-23 for PLX6amp: paths adapted to this repository (copied from Legacygram's ios/tools/setup_toolchain.sh).
# Modified on 2026-12-24 for PLX6amp: OpenSSL 3.5 LTS by default, 1.1.1w only on request.
# Modified on 2026-12-24 for PLX6amp: the OpenSSL 3.5 recipe comes from the openssl-ios6 repository.
# Prepares toolchain/ (Linux x86_64): Theos toolchain, iPhoneOS 9.3 SDK and OpenSSL 3.5 LTS for armv7 and armv7s
# (toolchain/openssl3, built by the openssl-ios6 recipe at the commit fixed in tools/openssl-ios6.pin, which is fetched
# into toolchain/openssl-ios6; OPENSSL_IOS6_DIR=/checkout uses a local copy without network).
#   tools/setup_toolchain.sh                then   make TC=toolchain ipa
#   tools/setup_toolchain.sh --with-1.1.1   also builds 1.1.1w (end of life) in toolchain/openssl, for make OSSL=1.1.1
# Needs no root. Downloads about 150 MB (about 10 more with --with-1.1.1); the hashes are those of the files used for the
# first successful build. The Apple SDK is not part of this repository: check that you are allowed to use it.
set -euo pipefail
OLD=0
case "${1:-}" in
  "") ;;
  --with-1.1.1) OLD=1 ;;
  *) echo "usage: $0 [--with-1.1.1]" >&2; exit 2 ;;
esac
TOOLS="$(cd "$(dirname "$0")" && pwd)"
ROOT="${TOOLS%/*}/toolchain"
mkdir -p "$ROOT/dl"; cd "$ROOT"
get() { # url file sha256
  [ -f "dl/$2" ] || curl -fL -o "dl/$2" "$1"
  echo "$3  dl/$2" | sha256sum -c -
}
get https://github.com/L1ghtmann/llvm-project/releases/download/test-210562a/iOSToolchain-x86_64.tar.xz iOSToolchain-x86_64.tar.xz \
    a72a7a577e2fbe2838b6b5e9c72034fa7d114af96f0e1d4b016f18730ce4056e
get https://github.com/theos/sdks/releases/download/master-146e41f/iPhoneOS9.3.sdk.tar.xz sdk93.tar.xz \
    39df195271aadab894e740ae957005b9af8090593399dffc9aa6204008de3cc1
[ -d linux ] || tar xJf dl/iOSToolchain-x86_64.tar.xz
[ -d iPhoneOS9.3.sdk ] || tar xJf dl/sdk93.tar.xz
# The package mentions liblaunch.dylib but does not ship its .tbd: ld64 would stop.
sed -i 's# /usr/lib/system/liblaunch.dylib,##' iPhoneOS9.3.sdk/usr/lib/libSystem.B.tbd
# The libsystem_c stub omits the functions resolved at run time (memcpy & co.), present on every iOS.
C=iPhoneOS9.3.sdk/usr/lib/system/libsystem_c.tbd
for f in _memchr _memcmp _memcpy _memmove _memset _strchr _strcmp _strncmp; do
  grep -qE "[ ,]$f[ ,]" "$C" || sed -i "0,/symbols: *\[ /s//&$f, /" "$C"
done
# OpenSSL 3.5 LTS. RECIPE-COMMIT says which recipe built toolchain/openssl3: another one means build again.
RECIPE="$("$TOOLS/openssl_ios6.sh" dir)"
. "$TOOLS/openssl-ios6.pin"
if [ ! -f openssl3/lib/libssl.a ] || [ "$(cat openssl3/RECIPE-COMMIT 2>/dev/null)" != "$OPENSSL_IOS6_COMMIT" ]; then
  get https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz openssl-3.5.10.tar.gz \
      809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
  TC="$ROOT" OUT_ROOT="$ROOT/ossl3-build" TARBALL="$ROOT/dl/openssl-3.5.10.tar.gz" "$RECIPE/build.sh" tls
  TC="$ROOT" OUT_ROOT="$ROOT/ossl3-build" "$RECIPE/check_symbols.sh" tls
  rm -rf openssl3; cp -r ossl3-build/out/tls openssl3
  echo "$OPENSSL_IOS6_COMMIT" > openssl3/RECIPE-COMMIT
fi
# OpenSSL 1.1.1w, only on request
if [ "$OLD" = 1 ]; then
get https://github.com/openssl/openssl/releases/download/OpenSSL_1_1_1w/openssl-1.1.1w.tar.gz openssl-1.1.1w.tar.gz \
    cf3098950cb4d853ad95c0841f1f9c6d3dc102dccfcacd521d93925208b76ac8
mkdir -p cross/SDKs openssl/lib; ln -sfn "$ROOT/iPhoneOS9.3.sdk" cross/SDKs/iPhoneOS9.3.sdk
B="$ROOT/linux/iphone/bin"; export CROSS_TOP="$ROOT/cross" CROSS_SDK=iPhoneOS9.3.sdk
for a in armv7 armv7s; do
  if [ ! -f "ossl-$a/libcrypto.a" ]; then
    rm -rf "ossl-$a" openssl-1.1.1w; tar xzf dl/openssl-1.1.1w.tar.gz; mv openssl-1.1.1w "ossl-$a"
    ( cd "ossl-$a"
      CC="$B/clang" AR="$B/llvm-ar" RANLIB="$B/llvm-ranlib" ./Configure ios-cross no-shared no-tests no-ui-console no-dso no-ssl3 no-comp
      sed -i "s/-arch armv7 /-arch $a /g; s/-mios-version-min=6.0.0/-target $a-apple-ios6.0/g" Makefile
      make -j"$(nproc)" build_generated; make -j"$(nproc)" libcrypto.a )
  fi
done
"$B/lipo" -create ossl-armv7/libcrypto.a ossl-armv7s/libcrypto.a -output openssl/lib/libcrypto.a
# libssl.a: the same configured tree just needs one more target. The generated Makefile
# has an unusable ar/ranlib prefix, hence the explicit llvm tools. The Apple linker only reads a Darwin-style (__.SYMDEF) index, which
# llvm-ranlib does not write for this archive, so the members are repacked with llvm-ar --format=darwin.
for a in armv7 armv7s; do
  if [ ! -f "ossl-$a/libssl.a" ]; then
    ( cd "ossl-$a"; make -j"$(nproc)" libssl.a AR="$B/llvm-ar" RANLIB="$B/llvm-ranlib" ) || true
    if [ -f "ossl-$a/libssl.a" ]; then
      t="$(mktemp -d)"; abs="$PWD/ossl-$a/libssl.a"
      ( cd "$t" && "$B/llvm-ar" x "$abs" && "$B/llvm-ar" --format=darwin rcs new.a *.o ) && cp "$t/new.a" "$abs"
      rm -rf "$t"
    fi
  fi
done
"$B/lipo" -create ossl-armv7/libssl.a ossl-armv7s/libssl.a -output openssl/lib/libssl.a
rm -rf openssl/include; cp -r ossl-armv7/include openssl/include
fi
echo "Ready: make TC=toolchain ipa"
[ "$OLD" = 0 ] || echo "OpenSSL 1.1.1w: make TC=toolchain OSSL=1.1.1 ipa"
