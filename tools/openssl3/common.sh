# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
# Version, configure options and download, shared by build.sh and build_host.sh (which set ROOT and PROFILE).
VER=3.5.10
SHA=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
TAR="${TARBALL:-$ROOT/dl/openssl-$VER.tar.gz}"
# For both profiles: no configuration file and no modules, randomness from /dev/urandom (iOS 6 has no getentropy).
# The scripts also define BROKEN_CLANG_ATOMICS: 64-bit atomics go through locks, iOS has no libatomic (see README).
COMMON=(no-shared no-dso no-module no-engine no-legacy no-apps no-tests no-docs no-async no-comp no-ui-console
    no-autoload-config no-filenames --with-rand-seed=devrandom
    no-ssl3 no-tls1 no-tls1_1 no-weak-ssl-ciphers
    no-quic no-ml-kem no-ml-dsa no-slh-dsa no-sm2 no-sm3 no-sm4 no-aria no-camellia no-seed no-idea no-bf no-cast
    no-md4 no-mdc2 no-rc2 no-rc4 no-rc5 no-rmd160 no-whirlpool no-siphash
    no-cmp no-cms no-ct no-ts no-srp no-gost no-ec2m no-nextprotoneg no-multiblock)
case "$PROFILE" in
    plx) EXTRA=(no-dtls no-srtp no-ocsp) ;;
    full) EXTRA=() ;;
    *) echo "unknown profile: $PROFILE (plx or full)"; exit 1 ;;
esac

fetch_source() {
    if [ ! -f "$TAR" ]; then
        mkdir -p "$(dirname "$TAR")"
        curl -fL -o "$TAR" "https://github.com/openssl/openssl/releases/download/openssl-$VER/openssl-$VER.tar.gz"
    fi
    echo "$SHA  $TAR" | sha256sum -c -
}
