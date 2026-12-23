/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_eq.h"
#include "mp_gain.h"
#include <math.h>
#include <string.h>
#ifdef __APPLE__
#include <mach/mach_time.h>
#else
#include <time.h>
#endif

#define ONE (1 << 28)
#define SHIFT 12                        /* int16 -> Q27: 24 dB of headroom in the int32 */
#define BLOCK 256
#define EQ_Q 1.41                       /* about one octave */
#define RATE 44100.0

const int mp_eq_freq[MP_EQ_BANDS] = { 31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000 };

#ifdef __APPLE__
static mach_timebase_info_data_t timebase;
static uint64_t ticks(void) { return mach_absolute_time(); }
static uint32_t ns(uint64_t d) { return timebase.denom ? (uint32_t)(d * timebase.numer / timebase.denom) : 0; }
#else
static uint64_t ticks(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000000u + (uint64_t)t.tv_nsec;
}
static uint32_t ns(uint64_t d) { return (uint32_t)d; }
#endif

static double magnitude(const int32_t c[5], double w)
{
    double b0 = c[0], b1 = c[1], b2 = c[2], a1 = c[3], a2 = c[4], one = ONE;
    double nr = b0 + b1 * cos(w) + b2 * cos(2 * w), ni = b1 * sin(w) + b2 * sin(2 * w);
    double dr = one + a1 * cos(w) + a2 * cos(2 * w), di = a1 * sin(w) + a2 * sin(2 * w);
    return sqrt((nr * nr + ni * ni) / (dr * dr + di * di));
}

double mp_eq_response(const mp_eq_set *s, double hz)
{
    double w = 2 * M_PI * hz / RATE, m;
    int b;
    if (!s->on) return 0;
    m = (double)s->pre / ONE;
    for (b = 0; b < MP_EQ_BANDS; b++)
        if (s->bands & 1u << b) m *= magnitude(s->c[b], w);
    return 20 * log10(m);
}

void mp_eq_design(mp_eq_set *s, int on, const int gain_mdb[MP_EQ_BANDS])
{
    double top = 0;
    int b, i;
    memset(s, 0, sizeof *s);
    s->pre = ONE;
    if (!on) return;
    for (b = 0; b < MP_EQ_BANDS; b++) {
        int g = gain_mdb[b] > MP_EQ_MAX_MDB ? MP_EQ_MAX_MDB : gain_mdb[b] < -MP_EQ_MAX_MDB ? -MP_EQ_MAX_MDB : gain_mdb[b];
        double a, w, alpha, a0;
        if (!g) continue;
        a = pow(10.0, g / 40000.0);
        w = 2 * M_PI * mp_eq_freq[b] / RATE;
        alpha = sin(w) / (2 * EQ_Q);
        a0 = 1 + alpha / a;
        s->c[b][0] = (int32_t)lround((1 + alpha * a) / a0 * ONE);
        s->c[b][1] = (int32_t)lround(-2 * cos(w) / a0 * ONE);
        s->c[b][2] = (int32_t)lround((1 - alpha * a) / a0 * ONE);
        s->c[b][3] = s->c[b][1];
        s->c[b][4] = (int32_t)lround((1 - alpha / a) / a0 * ONE);
        s->bands |= 1u << b;
    }
    if (!s->bands) return;
    s->on = 1;
    /* highest point of the curve, on a grid fine enough for bands an octave apart */
    for (i = 0; i <= 480; i++) {
        double db = mp_eq_response(s, 20 * pow(2.0, i / 48.0));
        if (db > top) top = db;
    }
    if (top > 0) s->pre = (int32_t)(ONE * pow(10.0, -top / 20));
}

void mp_eq_init(mp_eq *e)
{
    memset(e, 0, sizeof *e);
    e->box.pre = e->bank[0].set.pre = e->bank[1].set.pre = ONE;
#ifdef __APPLE__
    mach_timebase_info(&timebase);
#endif
}

void mp_eq_publish(mp_eq *e, const mp_eq_set *s)
{
    uint32_t n = __atomic_load_n(&e->serial, __ATOMIC_RELAXED);
    __atomic_store_n(&e->serial, n + 1, __ATOMIC_RELAXED);
    __atomic_thread_fence(__ATOMIC_RELEASE);
    e->box = *s;
    __atomic_store_n(&e->serial, n + 2, __ATOMIC_RELEASE);
}

/* 1 = `out` holds a set not taken yet. Never waits: a set being written is taken at the next call. */
static int take(mp_eq *e, mp_eq_set *out)
{
    uint32_t n = __atomic_load_n(&e->serial, __ATOMIC_ACQUIRE);
    if (n == e->seen || (n & 1)) return 0;
    *out = e->box;
    __atomic_thread_fence(__ATOMIC_ACQUIRE);
    if (__atomic_load_n(&e->serial, __ATOMIC_RELAXED) != n) return 0;
    e->seen = n;
    return 1;
}

void mp_eq_reset(mp_eq *e)
{
    mp_eq_set s;
    if (take(e, &s)) e->bank[e->cur].set = s;
    else s = e->bank[e->cur].set;
    memset(e->bank, 0, sizeof e->bank);
    e->bank[e->cur].set = s;
    e->bank[!e->cur].set.pre = ONE;
    e->left = 0;
}

/* ---- callback ---- */

static inline int32_t sat32(int64_t v)
{
    return v > INT32_MAX ? INT32_MAX : v < INT32_MIN ? INT32_MIN : (int32_t)v;
}

/* one block through one bank: in (int16, stereo) -> out (Q27, stereo) */
static void run_bank(mp_eq_bank *k, const int16_t *in, int32_t *out, uint32_t frames)
{
    uint32_t i;
    int b, ch;
    if (!k->set.on) {
        for (i = 0; i < 2 * frames; i++) out[i] = (int32_t)in[i] * (1 << SHIFT);
        return;
    }
    for (i = 0; i < 2 * frames; i++)
        out[i] = (int32_t)(((int64_t)in[i] * k->set.pre) >> (28 - SHIFT));
    for (b = 0; b < MP_EQ_BANDS; b++) {
        if (!(k->set.bands & 1u << b)) continue;
        for (ch = 0; ch < 2; ch++) {
            const int32_t b0 = k->set.c[b][0], b1 = k->set.c[b][1], b2 = k->set.c[b][2],
                          a1 = k->set.c[b][3], a2 = k->set.c[b][4];
            int32_t x1 = k->s[b][ch].x1, x2 = k->s[b][ch].x2, y1 = k->s[b][ch].y1, y2 = k->s[b][ch].y2;
            uint32_t err = k->s[b][ch].err;
            int32_t *p = out + ch;
            for (i = 0; i < frames; i++, p += 2) {
                int32_t x = *p, y;
                int64_t acc = (int64_t)err;
                acc += (int64_t)b0 * x;
                acc += (int64_t)b1 * x1;
                acc += (int64_t)b2 * x2;
                acc -= (int64_t)a1 * y1;
                acc -= (int64_t)a2 * y2;
                err = (uint32_t)acc & (ONE - 1);
                y = sat32(acc >> 28);
                x2 = x1; x1 = x; y2 = y1; y1 = y;
                *p = y;
            }
            k->s[b][ch].x1 = x1; k->s[b][ch].x2 = x2; k->s[b][ch].y1 = y1; k->s[b][ch].y2 = y2;
            k->s[b][ch].err = err;
        }
    }
}

/* Q27 -> int16; a filtered signal above the knee is bent towards full scale instead of clipped */
static inline int16_t output(int32_t q, int filtered)
{
    int32_t v = (int32_t)(((int64_t)q + (1 << (SHIFT - 1))) >> SHIFT);
    return (int16_t)mp_gain_shape(v, filtered);
}

void mp_eq_process(mp_eq *e, int16_t *s, uint32_t frames)
{
    mp_eq_set next;
    uint64_t t0;
    uint32_t done = frames;
    if (!e->left && take(e, &next)) {
        mp_eq_bank *from = &e->bank[e->cur], *to = &e->bank[!e->cur];
        if (next.on || from->set.on) {
            if (from->set.on) *to = *from;          /* the history carries over: no start-up transient */
            else memset(to->s, 0, sizeof to->s);
            to->set = next;
            e->cur = !e->cur;
            e->left = MP_EQ_FADE;
        }
    }
    if (!e->left && !e->bank[e->cur].set.on) return;
    t0 = ticks();
    while (frames) {
        int32_t a[2 * BLOCK], b[2 * BLOCK];
        uint32_t n = frames < BLOCK ? frames : BLOCK, i;
        mp_eq_bank *to = &e->bank[e->cur], *from = &e->bank[!e->cur];
        if (e->left && e->left < n) n = e->left;
        run_bank(to, s, a, n);
        if (e->left) {
            run_bank(from, s, b, n);
            for (i = 0; i < n; i++) {
                int32_t w = (int32_t)(MP_EQ_FADE - e->left + i + 1);       /* 1 .. MP_EQ_FADE */
                int c;
                for (c = 0; c < 2; c++) {
                    int32_t v = (int32_t)(((int64_t)b[2 * i + c] * (MP_EQ_FADE - w) + (int64_t)a[2 * i + c] * w) / MP_EQ_FADE);
                    s[2 * i + c] = output(v, 1);
                }
            }
            e->left -= n;
        } else if (to->set.on)
            for (i = 0; i < 2 * n; i++) s[i] = output(a[i], 1);
        s += 2 * n; frames -= n;
    }
    __atomic_store_n(&e->cost_ns, e->cost_ns + ns(ticks() - t0), __ATOMIC_RELAXED);
    __atomic_store_n(&e->cost_frames, e->cost_frames + done, __ATOMIC_RELAXED);
}
