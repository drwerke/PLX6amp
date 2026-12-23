/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_xfade.h"
#include "mp_gain.h"
#include <math.h>
#include <pthread.h>

#define STEPS 256
static int32_t quarter[STEPS + 2];          /* sin(0 .. pi/2), Q15 */
static pthread_once_t once = PTHREAD_ONCE_INIT;

static void table(void)
{
    int i;
    for (i = 0; i <= STEPS; i++) quarter[i] = (int32_t)lround(32768 * sin(i * M_PI / (2 * STEPS)));
    quarter[STEPS + 1] = quarter[STEPS];
}

/* x: 0 .. 1 in Q16 */
static int32_t sine(uint32_t x)
{
    uint32_t i = x >> 8, f = x & 255;
    return quarter[i] + (((quarter[i + 1] - quarter[i]) * (int32_t)f) >> 8);
}

void mp_xfade_curve(uint32_t i, uint32_t n, int32_t *out, int32_t *in)
{
    uint32_t t = (uint32_t)(((uint64_t)i << 16) / n);
    pthread_once(&once, table);
    *out = sine(65536 - t);
    *in = sine(t);
}

static int32_t magnitude(int32_t v) { return v < 0 ? -v : v; }

/* The sum is bent only above the louder of the two sides, so that each end of the fade, where one side is silent,
 * joins the unmixed samples exactly. */
static int16_t sum(int32_t a, int32_t wa, int32_t b, int32_t wb)
{
    int32_t v = (int32_t)(((int64_t)a * wa + (int64_t)b * wb + 16384) >> 15), x = magnitude(v), knee = MP_GAIN_KNEE;
    int32_t pa = (int32_t)(((int64_t)magnitude(a) * wa) >> 15), pb = (int32_t)(((int64_t)magnitude(b) * wb) >> 15);
    if (pa > knee) knee = pa;
    if (pb > knee) knee = pb;
    if (knee > 32767) knee = 32767;
    if (x > knee) {
        int64_t over = x - knee, room = 32767 - knee;
        x = knee + (room ? (int32_t)(over * room / (over + room)) : 0);
        v = v < 0 ? -x : x;
    }
    return (int16_t)v;
}

static int32_t gained(int16_t s, int32_t target)
{
    return mp_gain_shape((int32_t)(((int64_t)s * (target & 0xffff) + 2048) >> 12), !!(target & MP_GAIN_LIMIT));
}

void mp_xfade_mix(tgl_ring *r, uint32_t pos, const int16_t *b, uint32_t frames, int32_t ga, int32_t gb, int16_t *saved)
{
    uint32_t i, c;
    for (i = 0; i < frames; i++) {
        int32_t wa, wb;
        mp_xfade_curve(i, frames, &wa, &wb);
        for (c = 0; c < 2; c++) {
            uint32_t k = 2 * i + c, at = (pos + k) & r->mask;
            saved[k] = r->buf[at];
            r->buf[at] = sum(gained(saved[k], ga), wa, gained(b[k], gb), wb);
        }
    }
}

void mp_xfade_restore(tgl_ring *r, uint32_t pos, const int16_t *saved, uint32_t samples)
{
    uint32_t i;
    for (i = 0; i < samples; i++) r->buf[(pos + i) & r->mask] = saved[i];
}
