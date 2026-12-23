/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Ten-band equaliser in fixed point, run by the audio callback so that a change is heard at once (not after the
 * buffered audio). Peaking biquads (direct form I, Q28 coefficients, Q27 signal, truncation error fed back): no
 * floating point in the callback, so no denormals. A negative preamp equal to the highest point of the combined
 * curve keeps the boost from clipping; what still overshoots meets the same soft limiter as the volume levelling.
 * Every change runs the old and the new filters together for MP_EQ_FADE frames and cross-fades them.
 * With the equaliser off, or flat, the samples are not touched. */
#ifndef MP_EQ_H
#define MP_EQ_H
#include <stdint.h>

#define MP_EQ_BANDS 10
#define MP_EQ_MAX_MDB 12000
#define MP_EQ_FADE 2048                 /* frames */
extern const int mp_eq_freq[MP_EQ_BANDS];

typedef struct {
    int32_t on;                         /* 0 = untouched samples */
    int32_t pre;                        /* preamp, Q28, at most 1.0 */
    uint32_t bands;                     /* bit n: band n is not flat */
    int32_t c[MP_EQ_BANDS][5];          /* b0 b1 b2 a1 a2, Q28 */
} mp_eq_set;

typedef struct {
    mp_eq_set set;
    struct { int32_t x1, x2, y1, y2; uint32_t err; } s[MP_EQ_BANDS][2];
} mp_eq_bank;

typedef struct {
    mp_eq_set box;                      /* mailbox: one writer, read by the callback */
    uint32_t serial;                    /* odd while it is being written */
    uint32_t seen;
    mp_eq_bank bank[2];
    int cur;
    uint32_t left;                      /* frames of cross-fade still to do */
    uint32_t cost_ns, cost_frames;      /* processing time and audio processed, for the diagnostics */
} mp_eq;

/* gains in thousandths of dB; on = 0 or all zero gives a set that changes nothing. Not for the callback. */
void mp_eq_design(mp_eq_set *s, int on, const int gain_mdb[MP_EQ_BANDS]);
/* combined response of a set at hz, in dB, preamp included */
double mp_eq_response(const mp_eq_set *s, double hz);

void mp_eq_init(mp_eq *e);
void mp_eq_publish(mp_eq *e, const mp_eq_set *s);          /* one thread at a time */
void mp_eq_reset(mp_eq *e);             /* forgets the filter history and takes the latest set. Callback stopped. */
/* callback: interleaved stereo. No locks, allocations or waiting. */
void mp_eq_process(mp_eq *e, int16_t *s, uint32_t frames);
#endif
