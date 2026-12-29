/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_adts.h"
#include <stdio.h>
#include <string.h>

#define MAX_JUNK 65536

/* Length in bytes of the frame with the 7 byte header h, 0 if it is not a header. *rate: sampling rate of the header;
 * *samples: 1024 for each of the 1 to 4 raw data blocks of the frame.
 *
 * HE-AAC in ADTS is signalled implicitly: the header gives the rate of the core, half of what comes out of the decoder,
 * and the core has 1024 samples per block. Samples over rate is the right duration either way. */
static long frame(const unsigned char *h, long *rate, long *samples)
{
    static const long sr[13] = { 96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350 };
    int si, blocks;
    long len, head;
    if (h[0] != 0xff || (h[1] & 0xf6) != 0xf0) return 0;    /* synchronisation and layer 00 */
    si = (h[2] >> 2) & 15;
    if (si > 12) return 0;
    len = ((long)(h[3] & 3) << 11) | ((long)h[4] << 3) | (h[5] >> 5);
    blocks = (h[6] & 3) + 1;
    head = h[1] & 1 ? 7 : 7 + 2 * blocks;                   /* CRC, and the positions of the further blocks */
    if (len <= head) return 0;
    *rate = sr[si];
    *samples = 1024L * blocks;
    return len;
}

/* what may not change inside a stream: MPEG version, profile, sampling rate, channels */
static unsigned fixed_part(const unsigned char *h)
{
    return ((unsigned)(h[1] & 0x08) << 16) | ((unsigned)(h[2] & 0xfd) << 8) | (h[3] & 0xc0);
}

int mp_adts_scan(const char *path, long long at_ms, mp_adts_info *o)
{
    FILE *f = fopen(path, "rb");
    long long pos = 0, size, total = 0;                     /* total: samples */
    long rate = 0;
    unsigned fixed = 0;
    unsigned char h[10];
    int found = 0;
    memset(o, 0, sizeof *o);
    if (!f) return 0;
    if (fseek(f, 0, SEEK_END) || (size = ftell(f)) < 0) { fclose(f); return 0; }
    while (pos < size) {
        size_t n;
        long len, r = 0, s = 0;
        if (fseek(f, (long)pos, SEEK_SET)) break;
        n = fread(h, 1, sizeof h, f);
        if (!n) break;
        if (n >= 10 && !memcmp(h, "ID3", 3)) {
            long long t = 10 + (((long long)(h[6] & 127) << 21) | ((h[7] & 127) << 14) | ((h[8] & 127) << 7) | (h[9] & 127));
            if (h[5] & 0x10) t += 10;
            if (pos + t > size) { o->truncated = 1; break; }
            pos += t;
            continue;
        }
        if (size - pos == 128 && n >= 3 && !memcmp(h, "TAG", 3)) break;
        len = n >= 7 ? frame(h, &r, &s) : 0;
        if (len && rate && fixed_part(h) != fixed) len = 0;
        if (!len) {
            /* a header cut in two at the very end */
            if (n < 7 && h[0] == 0xff && (n < 2 || (h[1] & 0xf6) == 0xf0)) { o->truncated = 1; break; }
            if (!o->frames) o->lead++;
            o->junk++; pos++;
            if (o->junk > MAX_JUNK) break;
            continue;
        }
        if (pos + len > size) { o->truncated = 1; break; }
        if (!rate) { rate = r; fixed = fixed_part(h); }
        if (at_ms >= 0 && !found && (total + 2 * s) * 1000 > at_ms * rate) {
            o->off = pos; o->off_ms = total * 1000 / rate; found = 1;
        }
        total += s;
        o->frames++;
        pos += len;
    }
    fclose(f);
    o->ms = rate ? total * 1000 / rate : 0;
    if (!found) { o->off = 0; o->off_ms = 0; }
    return o->frames > 0;
}
