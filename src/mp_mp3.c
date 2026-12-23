/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_mp3.h"
#include <stdio.h>
#include <string.h>

/* length in bytes of the frame with header h, 0 if it is not a header; adds its duration in microseconds */
static long frame(const unsigned char *h, long long *us)
{
    static const int br1[3][15] = { { 0,32,64,96,128,160,192,224,256,288,320,352,384,416,448 },
                                    { 0,32,48,56,64,80,96,112,128,160,192,224,256,320,384 },
                                    { 0,32,40,48,56,64,80,96,112,128,160,192,224,256,320 } };
    static const int br2[2][15] = { { 0,32,48,56,64,80,96,112,128,144,160,176,192,224,256 },
                                    { 0,8,16,24,32,40,48,56,64,80,96,112,128,144,160 } };
    static const int sr[3] = { 44100, 48000, 32000 };
    int ver, layer, bi, si, pad, kbps, rate, samples;
    if (h[0] != 0xff || (h[1] & 0xe0) != 0xe0) return 0;
    ver = (h[1] >> 3) & 3;                 /* 3 = MPEG1, 2 = MPEG2, 0 = MPEG2.5 */
    layer = 4 - ((h[1] >> 1) & 3);         /* 1..3 */
    bi = h[2] >> 4; si = (h[2] >> 2) & 3; pad = (h[2] >> 1) & 1;
    if (ver == 1 || layer == 4 || !bi || bi == 15 || si == 3) return 0;
    kbps = ver == 3 ? br1[layer - 1][bi] : br2[layer == 1 ? 0 : 1][bi];
    rate = sr[si] >> (ver == 3 ? 0 : ver == 2 ? 1 : 2);
    samples = layer == 1 ? 384 : layer == 2 || ver == 3 ? 1152 : 576;
    if (us) *us = (long long)samples * 1000000 / rate;
    if (layer == 1) return (12000 * kbps / rate + pad) * 4;
    return samples / 8 * 1000 * kbps / rate + pad;
}

int mp_mp3_scan(const char *path, long long at_ms, mp_mp3_info *o)
{
    FILE *f = fopen(path, "rb");
    long long pos = 0, size, us = 0, at_us = at_ms < 0 ? -1 : at_ms * 1000;
    unsigned char h[10];
    int found = 0;
    memset(o, 0, sizeof *o);
    if (!f) return 0;
    if (fseek(f, 0, SEEK_END) || (size = ftell(f)) < 0) { fclose(f); return 0; }
    while (pos < size) {
        size_t n;
        long len;
        long long d = 0;
        if (fseek(f, (long)pos, SEEK_SET)) break;
        n = fread(h, 1, sizeof h, f);
        if (n >= 10 && !memcmp(h, "ID3", 3)) {
            long long t = 10 + (((long long)(h[6] & 127) << 21) | ((h[7] & 127) << 14) | ((h[8] & 127) << 7) | (h[9] & 127));
            if (h[5] & 0x10) t += 10;
            if (pos + t > size) { o->truncated = 1; break; }
            pos += t;
            continue;
        }
        if (size - pos == 128 && n >= 3 && !memcmp(h, "TAG", 3)) break;
        len = n >= 4 ? frame(h, &d) : 0;
        if (!len) {
            /* a header cut in two at the very end */
            if (n < 4 && n >= 1 && h[0] == 0xff) { o->truncated = 1; break; }
            o->junk++; pos++;
            if (o->junk > 65536) break;
            continue;
        }
        if (pos + len > size) { o->truncated = 1; break; }
        if (at_us >= 0 && !found && us + d * 2 > at_us) { o->off = pos; o->off_ms = us / 1000; found = 1; }
        us += d;
        o->frames++;
        pos += len;
    }
    fclose(f);
    o->ms = us / 1000;
    if (at_us >= 0 && !found) { o->off = 0; o->off_ms = 0; }
    return o->frames > 0;
}
