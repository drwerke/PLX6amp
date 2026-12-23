#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
# The same version and options for this computer, for the tests of PLX6amp.
#   ./build_host.sh [asan|release]     result in host/<kind> (libssl.a, libcrypto.a, include/)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"; PROFILE=plx; KIND="${1:-asan}"; JOBS="${JOBS:-4}"
. "$ROOT/common.sh"
fetch_source
D="${OUT_ROOT:-$ROOT}/host/$KIND"; rm -rf "$D"; mkdir -p "$D"; tar xzf "$TAR" -C "$D" --strip-components=1
cd "$D"
for p in "$ROOT"/patches/*.patch; do [ -f "$p" ] && patch -p1 < "$p"; done
SAN=(); [ "$KIND" = asan ] && SAN=(enable-asan)
# same atomics fallback as the phone build, so the tests run the same code
./Configure --prefix=/nonexistent --openssldir=/nonexistent/ssl "${COMMON[@]}" "${EXTRA[@]}" "${SAN[@]}" -DBROKEN_CLANG_ATOMICS > configure.log
make -j"$JOBS" build_libs > build.log 2>&1 || { tail -40 build.log; exit 1; }
echo "Ready: $D"
