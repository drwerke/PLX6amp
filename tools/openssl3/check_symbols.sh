#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
# Checks the built libraries:  tools/openssl3/check_symbols.sh [plx|full]
#  1. every unresolved symbol is in the reviewed list ios6-symbols.txt
#  2. the SDK declares none of those functions as newer than iOS 6.0 (with a proof that the check can fail)
#  3. minos 6.0, no path of this computer
#  4. an executable links with EVERY object (-all_load), on both architectures
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="${OUT_ROOT:-$ROOT}/out/${1:-plx}"
TC="$(cd "${TC:-$ROOT/../../toolchain}" && pwd)"; B="$TC/linux/iphone/bin"; SDK="${SDK:-$TC/iPhoneOS9.3.sdk}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
R=0
for a in armv7 armv7s; do
    for l in libssl libcrypto; do "$B/lipo" -thin $a "$OUT/lib/$l.a" -output "$T/$l-$a.a"; done
    "$B/nm" -g "$T/libssl-$a.a" "$T/libcrypto-$a.a" 2>/dev/null |
        awk 'NF==3 && $2!="U"{d[$3]=1} NF==2 && $1=="U"{u[$2]=1} END{for(s in u) if(!(s in d)) print s}' | LC_ALL=C sort > "$T/und"
    new=$(LC_ALL=C comm -23 "$T/und" <(grep -v '^#' "$ROOT/ios6-symbols.txt" | LC_ALL=C sort))
    echo "$a: $(wc -l < "$T/und") external symbols, not in the list: ${new:-none}"; [ -z "$new" ] || R=1

    CC=("$B/clang" -target $a-apple-ios6.0 -isysroot "$SDK" -miphoneos-version-min=6.0)
    { for h in stdio stdlib string strings unistd fcntl poll time netdb dirent syslog signal pthread ctype errno sys/types sys/stat \
               sys/socket sys/ioctl sys/mman sys/time; do echo "#include <$h.h>"; done
      echo 'void *refs[] = {'
      sed -n 's/^_\([a-z].*\)$/    (void *)\&\1,/p' "$T/und"
      echo '    0 };'; } > "$T/ref.c"
    if "${CC[@]}" -Werror=unguarded-availability -c "$T/ref.c" -o "$T/ref.o" 2> "$T/ref.log"; then echo "$a: availability according to the headers: ok"
    else head "$T/ref.log"; R=1; fi
    printf '#include <string.h>\nvoid *p = (void *)&memset_s;\n' > "$T/neg.c"     # memset_s is iOS 7
    "${CC[@]}" -Werror=unguarded-availability -c "$T/neg.c" -o "$T/neg.o" 2>/dev/null && { echo "$a: the availability check does NOT fire"; R=1; }

    "$B/otool" -l "$T/libssl-$a.a" "$T/libcrypto-$a.a" | awk '/LC_VERSION_MIN_IPHONEOS/{getline; getline; print $2}' | sort | uniq -c |
        awk -v a=$a '{print a": minos "$2" in "$1" objects"; if($2!="6.0") bad=1} END{exit bad}' || R=1
    printf 'int main(void){return 0;}\n' > "$T/m.c"
    if "${CC[@]}" -fuse-ld="$B/ld" -Wl,-all_load "$T/m.c" "$T/libssl-$a.a" "$T/libcrypto-$a.a" -o "$T/all-$a" 2> "$T/link.log"; then
        echo "$a: full link ok"; else grep -v 'iOS Simulator' "$T/link.log" | head; R=1; fi
done
n=$(cat "$OUT/lib/"*.a | grep -a -c "$HOME" || true); echo "paths of this computer: $n"; [ "$n" = 0 ] || R=1
[ $R = 0 ] && echo "CHECKS PASSED" || echo "CHECKS FAILED"
exit $R
