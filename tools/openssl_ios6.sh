#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
# The OpenSSL 3.5 recipe, openssl-ios6, at the commit fixed in tools/openssl-ios6.pin.
#   tools/openssl_ios6.sh dir                    print its folder, fetching it into toolchain/openssl-ios6 if needed
#   tools/openssl_ios6.sh host [asan|release]    build the library for this computer (make test) with it,
#                                                into toolchain/ossl3-build/host/<kind>
# OPENSSL_IOS6_DIR=/folder: use that git checkout instead, without network; it must be at the same commit.
set -eu
TOP="$(cd "$(dirname "$0")/.." && pwd)"
. "$TOP/tools/openssl-ios6.pin"
die() { echo "openssl-ios6: $*" >&2; exit 1; }
# commit checked out in a folder that is itself a checkout (not one inside another repository), else nothing
head_of() { [ ! -e "$1/.git" ] || git -C "$1" rev-parse --verify -q HEAD || true; }

recipe() {
    if [ -n "${OPENSSL_IOS6_DIR:-}" ]; then
        d="$(cd "$OPENSSL_IOS6_DIR" 2>/dev/null && pwd)" || die "OPENSSL_IOS6_DIR is not a folder: $OPENSSL_IOS6_DIR"
    else
        d="$TOP/toolchain/openssl-ios6"
        if [ "$(head_of "$d")" != "$OPENSSL_IOS6_COMMIT" ]; then
            echo "openssl-ios6: fetching $OPENSSL_IOS6_COMMIT from $OPENSSL_IOS6_URL" >&2
            [ -e "$d/.git" ] || git init -q "$d"
            git -C "$d" fetch -q --depth 1 "$OPENSSL_IOS6_URL" "$OPENSSL_IOS6_COMMIT" ||
                die "cannot fetch that commit (no network, or not in the repository).
Without network, set OPENSSL_IOS6_DIR to a checkout of $OPENSSL_IOS6_URL at that commit."
            git -C "$d" checkout -q --force --detach FETCH_HEAD
        fi
    fi
    head="$(head_of "$d")"
    [ "$head" = "$OPENSSL_IOS6_COMMIT" ] ||
        die "wrong commit in $d
  expected $OPENSSL_IOS6_COMMIT
  found    ${head:-none (not a git checkout)}"
    # a changed or added file (a patch, say) would end up in the library
    changed="$(git --no-optional-locks -C "$d" status --porcelain)" || die "git status failed in $d"
    [ -z "$changed" ] || die "local changes in $d:
$changed"
}

case "${1:-}" in
    dir)
        recipe
        echo "$d" ;;
    host)
        recipe
        # the archive is shared with setup_toolchain.sh; the recipe downloads it if missing and checks its hash
        TARBALL="$TOP/toolchain/dl/openssl-3.5.10.tar.gz" OUT_ROOT="$TOP/toolchain/ossl3-build" "$d/build_host.sh" "${2:-asan}" ;;
    *)
        echo "usage: $0 dir | host [asan|release]" >&2; exit 2 ;;
esac
