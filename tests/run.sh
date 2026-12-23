#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
# Host tests with ASan/UBSan. Needs OpenSSL 1.1.1 built for the host: HOSSL=/path/to/openssl-1.1.1w tests/run.sh
set -e
cd "$(dirname "$0")/.."
[ -f "$HOSSL/libssl.a" ] || { echo "set HOSSL to the folder of an OpenSSL 1.1.1w built for this computer"; exit 1; }
OUT=${OUT:-build/host}
mkdir -p "$OUT"
gcc -std=gnu99 -g -O1 -Wall -Wextra -Wno-unused-parameter -fsanitize=address,undefined -fno-sanitize-recover=undefined \
    -Isrc -isystem third_party/dr_flac -isystem "$HOSSL/include" -o "$OUT/mp_test" \
    tests/t_main.c src/mp_net.c src/mp_stream.c src/mp_player.c src/mp_flac.c src/tgl_resample.c src/mp_queue.c src/mp_shuffle.c src/tgl_plural.c \
    "$HOSSL/libssl.a" "$HOSSL/libcrypto.a" -lpthread -ldl -lm
python3 -B tests/run.py "$OUT/mp_test" "$OUT/tmp"
