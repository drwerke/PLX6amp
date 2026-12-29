/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Host tests of the ADTS walker: synthetic and malformed files.  Usage: t_adts FILE_TO_WRITE */
#include "mp_adts.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *path;
static int fails;
static unsigned char buf[1 << 20];
static size_t len;

static void check(const char *name, int ok)
{
    printf("%s %s\n", ok ? "ok   " : "FAIL ", name);
    fails += !ok;
}

static void put(const void *p, size_t n) { memcpy(buf + len, p, n); len += n; }
static void fill(int byte, size_t n) { memset(buf + len, byte, n); len += n; }

/* one frame of n bytes in all: sampling rate index, raw data blocks, with or without CRC */
static void frame(int si, size_t n, int blocks, int crc)
{
    unsigned char h[7] = { 0xff, (unsigned char)(crc ? 0xf0 : 0xf1), (unsigned char)(0x40 | si << 2),
                           (unsigned char)(0x80 | (n >> 11)), (unsigned char)(n >> 3), (unsigned char)((n & 7) << 5 | 0x1f),
                           (unsigned char)(0xfc | (blocks - 1)) };
    put(h, 7);
    fill(0x55, n - 7);
}

static int scan(long long at, mp_adts_info *o)
{
    FILE *f = fopen(path, "wb");
    if (!f) exit(3);
    fwrite(buf, 1, len, f);
    fclose(f);
    return mp_adts_scan(path, at, o);
}

static void stream(int si, int frames, int blocks, int crc)
{
    len = 0;
    while (frames--) frame(si, 371, blocks, crc);
}

#define WHOLE(o) (!(o).truncated && !(o).junk && !(o).lead)

int main(int argc, char **argv)
{
    mp_adts_info o;
    int i, b;
    if (argc < 2) return 2;
    path = argv[1];

    stream(4, 431, 1, 0);                                   /* 431 * 1024 samples at 44100 Hz */
    check("duration: samples over sampling rate", scan(-1, &o) && o.frames == 431 && o.ms == 10007 && WHOLE(o));
    for (b = 2; b <= 4; b++) {
        char name[64];
        stream(4, 100, b, 0);
        snprintf(name, sizeof name, "%d raw data blocks in a frame", b);
        check(name, scan(-1, &o) && o.frames == 100 && o.ms == 100LL * b * 1024 * 1000 / 44100 && WHOLE(o));
    }
    stream(4, 100, 1, 1);
    check("frames with CRC", scan(-1, &o) && o.frames == 100 && WHOLE(o));
    /* HE-AAC: the header carries half the output rate, the duration must not come out halved */
    stream(7, 216, 1, 0);
    check("HE-AAC signalled implicitly: full duration", scan(-1, &o) && o.ms == 216LL * 1024 * 1000 / 22050 && o.ms > 10000);

    stream(4, 10, 1, 0); len -= 100;
    check("last frame cut short", scan(-1, &o) && o.truncated && o.frames == 9);
    stream(4, 10, 1, 0); len -= 368;
    check("header cut short", scan(-1, &o) && o.truncated && o.frames == 9 && !o.junk);
    stream(4, 10, 1, 0); len -= 370;
    check("one byte of a header", scan(-1, &o) && o.truncated && o.frames == 9);

    stream(4, 10, 1, 0); fill(0, 5000);
    check("rubbish after the frames", scan(-1, &o) && o.junk == 5000 && !o.lead && o.frames == 10);
    len = 0; fill(0x20, 100); frame(4, 371, 1, 0);
    check("rubbish before the first frame", scan(-1, &o) && o.lead == 100 && o.frames == 1);
    len = 0; fill(0x3c, 300000);
    check("no frame at all: refused, and the walk gives up", !scan(-1, &o) && o.junk > 65536 && o.junk < 70000);
    len = 0;
    check("empty file", !scan(-1, &o));
    check("missing file", !mp_adts_scan("/nonexistent/x.aac", -1, &o));
    len = 0;
    for (i = 0; i < 100; i++) { unsigned char h[4] = { 0xff, 0xfb, 0x90, 0x64 }; put(h, 4); fill(0x55, 413); }
    check("an MP3 is not ADTS", !scan(-1, &o));

    len = 0; put("ID3\x03\x00\x00\x00\x00\x00\x0a", 10); fill(0, 10); frame(4, 371, 1, 0); put("TAG", 3); fill(0, 125);
    check("ID3 tags before and after are skipped", scan(-1, &o) && o.frames == 1 && WHOLE(o));
    len = 0; frame(4, 371, 1, 0); put("ID3\x03\x00\x00\x7f\x7f\x7f\x7f", 10);
    check("a tag longer than the file", scan(-1, &o) && o.truncated && o.frames == 1);
    stream(4, 5, 1, 0); frame(3, 371, 1, 0);
    check("a change of sampling rate is not a frame", scan(-1, &o) && o.frames == 5 && o.junk > 0);
    len = 0; frame(13, 371, 1, 0); frame(15, 371, 1, 0);
    check("reserved sampling rate indices", !scan(-1, &o));
    len = 0; { unsigned char h[7] = { 0xff, 0xf1, 0x50, 0x80, 0, 0, 0xfc }; for (i = 0; i < 1000; i++) put(h, 7); }
    check("frame length of zero: no loop, refused", !scan(-1, &o));
    len = 0; for (i = 0; i < 1000; i++) { frame(4, 9, 1, 0); buf[len - 8] = 0xf0; }
    check("frame no longer than its header and CRC", !scan(-1, &o));

    /* seeking: frames of different lengths, the offset found must be a frame boundary just before the point */
    {
        static size_t at_off[2000];
        int ok = 1;
        long long ms;
        len = 0;
        for (i = 0; i < 2000; i++) { at_off[i] = len; frame(4, 100 + (i * 37) % 400, 1, 0); }
        for (ms = 0; ms < 46000; ms += 997) {
            int k;
            long long frame_ms = 1024 * 1000 / 44100;
            if (!scan(ms, &o)) { ok = 0; break; }
            for (k = 0; k < 2000 && at_off[k] != (size_t)o.off; k++) { }
            ok = ok && k < 2000 && o.off_ms == k * 1024LL * 1000 / 44100 && o.off_ms <= ms && ms - o.off_ms <= 2 * frame_ms + 2;
        }
        check("seek position: a frame boundary at most two frames before the point", ok);
        check("point past the end: from the start", scan(999999, &o) && o.off == 0 && o.off_ms == 0);
    }

    /* hostile input: random bytes, and good streams with random damage. ASan and UBSan watch */
    {
        unsigned seed = 1;
        int ok = 1;
        for (i = 0; i < 3000; i++) {
            size_t n, k;
            len = 0;
            if (i & 1) for (k = 0; k < 20; k++) frame(i % 16, 9 + rand_r(&seed) % 300, 1 + k % 4, k & 1);
            else { n = rand_r(&seed) % 2000; for (k = 0; k < n; k++) buf[k] = (unsigned char)rand_r(&seed); len = n;
                   if (n > 2 && i % 4 == 0) { buf[0] = 0xff; buf[1] = 0xf1; } }
            for (k = 0; len && k < (size_t)(rand_r(&seed) % 8); k++) buf[rand_r(&seed) % len] ^= (unsigned char)rand_r(&seed);
            if (len) len -= rand_r(&seed) % (len < 50 ? len : 50);
            if (scan(rand_r(&seed) % 2000 - 1, &o)) ok = ok && o.off >= 0 && o.off <= (long long)len && o.ms >= 0;
        }
        check("3000 damaged files", ok);
    }
    remove(path);
    return fails ? 1 : 0;
}
