/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Frame header and CRCs as in the FLAC format specification (RFC 9639). */
#include "mp_flacseek.h"
#include <stdint.h>

#define PROBES 16

typedef struct { unsigned long long sample; unsigned block; int variable; } frame;

/* a header at p (n bytes available) that fits the stream; 0 = none */
static int header(const mp_flacseek_info *in, const unsigned char *p, size_t n, frame *f)
{
    static const unsigned rates[12] = { 0, 88200, 176400, 192000, 8000, 16000, 22050, 24000, 32000, 44100, 48000, 96000 };
    static const unsigned char depth[8] = { 0, 8, 12, 255, 16, 20, 24, 32 };
    unsigned bc, rc, cc, bits, block, rate, crc = 0, i, len, extra, k;
    unsigned long long num;
    if (n < 6 || p[0] != 0xFF || (p[1] & 0xFE) != 0xF8) return 0;
    bc = p[2] >> 4; rc = p[2] & 15; cc = p[3] >> 4; bits = depth[(p[3] >> 1) & 7];
    if (!bc || rc == 15 || cc > 10 || (p[3] & 1) || (bits && bits != in->bits)) return 0;
    if ((cc < 8 ? cc + 1 : 2) != in->channels) return 0;
    /* the number, coded like UTF-8 */
    for (extra = 0; extra < 8 && (p[4] & (0x80 >> extra)); extra++) { }
    if (extra == 1 || extra == 8) return 0;
    if (extra) extra--;
    num = extra ? p[4] & (0x3F >> extra) : p[4];
    len = 5 + extra;
    if (n < (size_t)len + 5) return 0;          /* at most 2 + 2 + 1 bytes follow, and a frame has more */
    for (i = 5; i < len; i++) {
        if ((p[i] & 0xC0) != 0x80) return 0;
        num = num << 6 | (p[i] & 0x3F);
    }
    if (bc == 1) block = 192;
    else if (bc < 6) block = 576u << (bc - 2);
    else if (bc == 6) block = p[len++] + 1u;
    else if (bc == 7) { block = (p[len] << 8 | p[len + 1]) + 1u; len += 2; }
    else block = 256u << (bc - 8);
    if (rc < 12) rate = rates[rc];
    else if (rc == 12) rate = p[len++] * 1000u;
    else { rate = (unsigned)(p[len] << 8 | p[len + 1]) * (rc == 14 ? 10 : 1); len += 2; }
    if ((rate && rate != in->rate) || block > in->max_block) return 0;
    for (i = 0; i < len; i++) {
        crc ^= p[i];
        for (k = 0; k < 8; k++) crc = (crc & 0x80 ? crc << 1 ^ 0x07 : crc << 1) & 0xFF;
    }
    if (crc != p[len]) return 0;
    f->variable = p[1] & 1;
    f->block = block;
    f->sample = f->variable ? num : num * in->max_block;    /* as dr_flac counts */
    return f->sample < in->total;
}

/* The frame at buf+at, `f` its header, is whole and right: the CRC-16 comes out where the next one begins (or at the end
 * of the file). Its end and the next header. 1 = yes, 0 = the buffer ends first, -1 = not a frame. */
static int whole(const mp_flacseek_info *in, const uint16_t *crc16, const unsigned char *buf, size_t len, int eof,
                 size_t at, const frame *f, size_t longest, size_t *end, frame *next)
{
    unsigned crc = 0;
    size_t i, stop = at + longest < len ? at + longest : len;
    for (i = at; i < stop; i++) {
        if (!crc && i > at + 6 && buf[i] == 0xFF && header(in, buf + i, len - i, next) && next->variable == f->variable &&
            next->sample == f->sample + f->block) {
            *end = i;
            return 1;
        }
        crc = (crc << 8 & 0xFFFF) ^ crc16[crc >> 8 ^ buf[i]];
    }
    if (eof && i == len && !crc && f->sample + f->block >= in->total) { *end = len; return 1; }
    /* a header cut by the end of the buffer cannot be told */
    return !eof && len < at + longest + 16 ? 0 : -1;
}

int mp_flacseek(const mp_flacseek_info *in, mp_flacseek_point lo, mp_flacseek_point hi, unsigned long long target,
                mp_flacseek_fetch fetch, void *ctx, unsigned char *buf, mp_flacseek_found *found)
{
    const long long W = MP_FLACSEEK_WINDOW;
    size_t longest = (size_t)in->max_block * in->channels * ((in->bits + 7) / 8 + 1) + 64;
    mp_flacseek_point low = { 0, in->first }, high = { in->total, in->length };     /* what is known for sure */
    mp_flacseek_point other;                 /* the bound before the last one, on the same side */
    long long width = in->length - in->first;
    uint16_t crc16[256];
    long long guess, start;
    unsigned i, k;
    int probe;

    if (!in->max_block || !in->channels || longest > (size_t)W / 3 || target >= in->total || in->first >= in->length) return 0;
    for (i = 0; i < 256; i++) {
        unsigned c = i << 8;
        for (k = 0; k < 8; k++) c = (c & 0x8000 ? c << 1 ^ 0x8005 : c << 1) & 0xFFFF;
        crc16[i] = (uint16_t)c;
    }
    if (hi.sample <= lo.sample || target < lo.sample || target > hi.sample) { lo = low; hi = high; }
    guess = lo.off + (long long)((double)(target - lo.sample) * (double)(hi.off - lo.off) / (double)(hi.sample - lo.sample));
    start = guess - W / 3;

    for (probe = 0; probe < PROBES; probe++) {
        size_t len, at = 0, end = 0, anchor;
        frame f, next;
        double per_sample = 0;
        int eof, r = -1, moved_low = 0;

        /* close to what is known: go on from there, which cannot miss */
        if (start - low.off < W / 4 || high.off - low.off <= W) start = low.off;
        if (start > in->length - W / 2) start = in->length - W / 2 > low.off ? in->length - W / 2 : low.off;
        len = (size_t)(in->length - start < W ? in->length - start : W);
        eof = start + (long long)len == in->length;
        if (!fetch(ctx, start, buf, len)) return 0;

        /* the first frame in the buffer that proves to be one */
        for (; at < len; at++) {
            if (buf[at] != 0xFF || !header(in, buf + at, len - at, &f)) continue;
            r = whole(in, crc16, buf, len, eof, at, &f, longest, &end, &next);
            if (r >= 0) break;
        }
        other = high;
        if (at >= len || r != 1) {                              /* none here: they all begin before */
            if (start <= low.off) return 0;
            high.off = start;
        } else if (f.sample > target) {                         /* too far */
            if (start + (long long)at <= low.off) return 0;
            high.off = start + (long long)at; high.sample = f.sample;
        } else {
            unsigned long long from = f.sample;
            anchor = at;
            for (;;) {                                          /* frame by frame */
                if (target < f.sample + f.block) {
                    found->off = start + (long long)at;
                    found->sample = f.sample;
                    found->base = start;
                    found->len = len;
                    return 1;
                }
                if (end >= len) return 0;
                at = end; f = next;
                r = whole(in, crc16, buf, len, eof, at, &f, longest, &end, &next);
                if (r < 0) return 0;                            /* damaged: not for this function */
                if (!r) break;
            }
            if (start + (long long)at <= low.off) return 0;
            other = low; moved_low = 1;
            low.off = start + (long long)at; low.sample = f.sample;
            if (f.sample > from) per_sample = (double)(at - anchor) / (double)(f.sample - from);
        }

        /* Next guess. The density just seen if the target is near; else along the line through the last two points
         * found on that side, which follows a density that changes along the file; else between the bounds. */
        guess = -1;
        if (per_sample > 0 && (double)(target - low.sample) * per_sample < 4.0 * (double)W)
            guess = low.off + (long long)((double)(target - low.sample) * per_sample);
        if (guess < 0 || guess >= high.off) {
            const mp_flacseek_point *near = moved_low ? &low : &high;
            guess = -1;
            if (other.sample != near->sample && near->sample < in->total) {
                double slope = (double)(other.off - near->off) / ((double)other.sample - (double)near->sample);
                if (slope > 0) guess = near->off + (long long)(((double)target - (double)near->sample) * slope);
            }
        }
        if (guess <= low.off || guess >= high.off) {
            if (high.sample <= low.sample) return 0;
            guess = low.off + (long long)((double)(target - low.sample) * (double)(high.off - low.off) /
                                          (double)(high.sample - low.sample));
        }
        /* every third probe the interval must have halved, or it is halved now */
        if (probe % 3 == 2) {
            if (high.off - low.off > width / 2) guess = low.off + (high.off - low.off) / 2;
            width = high.off - low.off;
        }
        start = guess - W / 3;
        if (high.off - start < W / 2) start = high.off - W * 3 / 4;      /* too close to a point known to be past */
        if (start < low.off) start = low.off;
    }
    return 0;
}
