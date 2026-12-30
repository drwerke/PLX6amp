#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
# Host tests with ASan/UBSan. They need OpenSSL built for this computer. Normally 3.5 LTS, built once with
#   tools/openssl_ios6.sh host asan          then   tests/run.sh   (or make test)
# Another folder with libssl.a, libcrypto.a and include/ (3.5, or 1.1.1w): HOSSL=/path tests/run.sh
set -e
cd "$(dirname "$0")/.."
HOSSL=${HOSSL:-toolchain/ossl3-build/host/asan}
[ -f "$HOSSL/libssl.a" ] && [ -f "$HOSSL/libcrypto.a" ] || {
    echo "no OpenSSL for this computer in $HOSSL: run tools/openssl_ios6.sh host asan, or set HOSSL" >&2; exit 1; }
OUT=${OUT:-build/host}
mkdir -p "$OUT"
gcc -std=gnu99 -g -O1 -Wall -Wextra -Wno-unused-parameter -fsanitize=address,undefined -fno-sanitize-recover=undefined \
    -Isrc -isystem third_party/dr_flac -isystem "$HOSSL/include" -o "$OUT/mp_test" \
    tests/t_main.c src/mp_net.c src/mp_stream.c src/mp_player.c src/mp_fmt.c src/mp_eq.c src/mp_xfade.c src/mp_flac.c src/mp_flacseek.c src/tgl_resample.c src/mp_queue.c src/mp_shuffle.c src/tgl_plural.c src/mp_gain.c src/mp_mp3.c src/mp_prep.c tests/t_gain.c tests/t_fx.c tests/t_prep.c tests/t_fmt.c \
    "$HOSSL/libssl.a" "$HOSSL/libcrypto.a" -lpthread -ldl -lm
python3 -B tests/run.py "$OUT/mp_test" "$OUT/tmp"
gcc -std=gnu99 -g -O1 -Wall -Wextra -Wno-unused-parameter -fsanitize=address,undefined -fno-sanitize-recover=undefined \
    -Isrc -isystem third_party/dr_flac -isystem "$HOSSL/include" -o "$OUT/dl_test" \
    tests/t_dl.c src/mp_dl.c src/mp_adts.c src/mp_mp3.c src/mp_net.c src/mp_stream.c src/mp_player.c src/mp_fmt.c src/mp_eq.c src/mp_xfade.c src/mp_flac.c src/mp_flacseek.c src/mp_gain.c src/tgl_resample.c \
    "$HOSSL/libssl.a" "$HOSSL/libcrypto.a" -lpthread -ldl -lm
python3 -B tests/dl.py "$OUT/dl_test" "$OUT/dltmp"
gcc -std=gnu99 -g -O1 -Wall -Wextra -fsanitize=address,undefined -fno-sanitize-recover=undefined -Isrc -o "$OUT/adts_test" \
    tests/t_adts.c src/mp_adts.c
"$OUT/adts_test" "$OUT/adts.aac"
gcc -std=gnu99 -g -O1 -Wall -Wextra -fsanitize=address,undefined -fno-sanitize-recover=undefined -Isrc -o "$OUT/index_test" \
    tests/t_index.c src/mp_index.c
"$OUT/index_test"
gcc -std=gnu99 -g -O1 -Wall -Wextra -fsanitize=address,undefined -fno-sanitize-recover=undefined -Isrc -o "$OUT/lrc_test" \
    tests/t_lrc.c src/mp_lrc.c
"$OUT/lrc_test"
gcc -std=gnu99 -g -O1 -Wall -Wextra -fsanitize=address,undefined -fno-sanitize-recover=undefined -Isrc -o "$OUT/stats_test" \
    tests/t_stats.c src/mp_stats.c
"$OUT/stats_test"
gcc -std=gnu99 -g -O1 -Wall -Wextra -fsanitize=address,undefined -fno-sanitize-recover=undefined -Isrc -o "$OUT/rateq_test" \
    tests/t_rateq.c src/mp_rateq.c
"$OUT/rateq_test" "$OUT/ratings.txt"
python3 -B tests/demo.py
gcc -std=gnu99 -g -O1 -Wall -Wextra -Wno-unused-parameter -fsanitize=address,undefined -fno-sanitize-recover=undefined \
    -Isrc -isystem third_party/dr_flac -isystem "$HOSSL/include" -o "$OUT/mem_test" \
    tests/t_mem.c src/mp_net.c src/mp_prep.c src/mp_stream.c src/mp_player.c src/mp_fmt.c src/mp_eq.c src/mp_xfade.c src/mp_flac.c src/mp_flacseek.c src/mp_gain.c src/tgl_resample.c src/mp_queue.c src/mp_shuffle.c \
    "$HOSSL/libssl.a" "$HOSSL/libcrypto.a" -lpthread -ldl -lm
# a small quarantine: freed blocks held back by ASan are not memory the program keeps
ASAN_OPTIONS=quarantine_size_mb=4 python3 -B tests/mem.py "$OUT/mem_test" "$OUT/memtmp"
gcc -std=gnu99 -g -O1 -Wall -Wextra -fsanitize=address,undefined -fno-sanitize-recover=undefined -Isrc -o "$OUT/find_test" \
    tests/t_find.c src/mp_find.c
"$OUT/find_test"
# seeking in a streamed FLAC: requests, exact audio, broken tables and servers
for v in "seek_test -DFRAMES=6000" "seek_test_all -DFRAMES=(1<<29)"; do
    gcc -std=gnu99 -g -O1 -Wall -Wextra -Wno-unused-parameter -fsanitize=address,undefined -fno-sanitize-recover=undefined \
        "${v#* }" -Isrc -isystem third_party/dr_flac -isystem "$HOSSL/include" -Wl,--wrap=mp_http_open -Wl,--wrap=mp_http_read \
        -o "$OUT/${v%% *}" tests/t_seek.c src/mp_net.c src/mp_stream.c src/mp_flac.c src/mp_flacseek.c src/mp_gain.c \
        "$HOSSL/libssl.a" "$HOSSL/libcrypto.a" -lpthread -ldl -lm
done
ASAN_OPTIONS=quarantine_size_mb=4 python3 -B tests/seek.py "$OUT/seek_test" "$OUT/seektmp"
gcc -std=gnu99 -g -O1 -Wall -Wextra -fsanitize=address,undefined -fno-sanitize-recover=undefined -Isrc -o "$OUT/radio_test" \
    tests/t_radio.c src/mp_radio.c
"$OUT/radio_test"
# the NEON equaliser (intrinsics emulated) against the C one, bit for bit
F="-std=gnu99 -g -O1 -Wall -Wextra -Wno-unused-parameter -fsanitize=address,undefined -fno-sanitize-recover=undefined -Isrc -Itests"
gcc $F -DMP_EQ_NEON_EMU -c src/mp_eq.c -o "$OUT/eq_neon.o"
gcc $F -c tests/eqbench_ref.c -o "$OUT/eq_ref.o"
gcc $F -o "$OUT/eq_test" tests/eqbench.c "$OUT/eq_neon.o" "$OUT/eq_ref.o" -lm
"$OUT/eq_test" cmp
# the choice of the connection: timing rules with scripted attempts, then real requests to fake servers
gcc -std=gnu99 -g -O1 -Wall -Wextra -Wno-unused-parameter -fsanitize=address,undefined -fno-sanitize-recover=undefined \
    -Isrc -isystem "$HOSSL/include" -o "$OUT/race_test" tests/t_race.c src/mp_race.c src/mp_probe.c src/mp_net.c \
    "$HOSSL/libssl.a" "$HOSSL/libcrypto.a" -lpthread -ldl
"$OUT/race_test"
python3 -B tests/race.py "$OUT/race_test" "$OUT/racetmp"
if echo 'int main(void){return 0;}' | gcc -fsanitize=thread -x c - -o "$OUT/tsan_probe" 2>/dev/null && "$OUT/tsan_probe" 2>/dev/null; then
    gcc -std=gnu99 -g -O1 -Wall -Wextra -Wno-unused-parameter -fsanitize=thread -DRACE_NO_NET -Isrc -o "$OUT/race_tsan" \
        tests/t_race.c src/mp_race.c -lpthread
    TSAN_OPTIONS=halt_on_error=1 "$OUT/race_tsan" 40 >/dev/null
    echo "connection choice: no data race (TSan, scripted part)"
fi
