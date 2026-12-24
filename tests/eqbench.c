/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* C against NEON equaliser: the same calls on the same signals, output and filter history compared bit for bit, then
 * the time each takes. On the phone: make eqbench. On a computer it is part of tests/run.sh, with the NEON intrinsics
 * emulated (tests/neon_emu.h). No audio device, no files. Argument "full": more samples; "cmp": no timing. */
#include "mp_eq.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef __APPLE__
#include <mach/mach_time.h>
#else
#include <time.h>
#endif

void ref_eq_init(mp_eq *e);
void ref_eq_publish(mp_eq *e, const mp_eq_set *s);
void ref_eq_reset(mp_eq *e);
void ref_eq_process(mp_eq *e, int16_t *s, uint32_t frames);

enum { NOISE, SILENCE, FULL, SQUARE, IMPULSE, QUIET, SINE, SIGNALS };
#define MAXF 4096

static mp_eq ref, fast;
static uint32_t rnd = 2463534242u;
static long long compared, limited;

static uint32_t random32(void)
{
    rnd ^= rnd << 13; rnd ^= rnd >> 17; rnd ^= rnd << 5;
    return rnd;
}

static void signal_fill(int16_t *s, uint32_t frames, int kind, uint32_t at)
{
    uint32_t i, c;
    for (i = 0; i < frames; i++, at++)
        for (c = 0; c < 2; c++) {
            int v = 0;
            switch (kind) {
            case NOISE: v = (int16_t)(random32() >> 16); break;
            case FULL: v = random32() & 1 ? 32767 : -32768; break;
            case SQUARE: v = (at / (c ? 701 : 23)) & 1 ? 32767 : -32768; break;
            case IMPULSE: v = at % 997 == c * 13 ? (at & 1 ? -32768 : 32767) : 0; break;
            case QUIET: v = (int)(random32() % 7) - 3; break;
            case SINE: v = (int)((at * (c ? 3u : 1u)) % 1400 < 700 ? (at % 700) * 40 : 28000 - (at % 700) * 40); break;
            }
            s[2 * i + c] = (int16_t)v;
        }
}

static void publish(const mp_eq_set *s, int fresh)
{
    ref_eq_publish(&ref, s);
    mp_eq_publish(&fast, s);
    if (fresh) { ref_eq_reset(&ref); mp_eq_reset(&fast); }
}

/* one call of each on the same samples; `shift` moves the buffer off 4-byte alignment. Buffers of the exact size. */
static void step(uint32_t frames, int kind, uint32_t at, int shift, const char *what)
{
    int16_t *a = malloc((2 * frames + shift) * sizeof *a + !frames), *b = malloc((2 * frames + shift) * sizeof *b + !frames);
    uint32_t i;
    if (!a || !b) { puts("out of memory"); exit(2); }
    signal_fill(a + shift, frames, kind, at);
    memcpy(b + shift, a + shift, 4 * (size_t)frames);
    ref_eq_process(&ref, a + shift, frames);
    mp_eq_process(&fast, b + shift, frames);
    for (i = 0; i < 2 * frames; i++) {
        if (a[shift + i] != b[shift + i]) {
            printf("DIFFERENT: %s, signal %d, block %u, sample %u: %d %d\n", what, kind, frames, i, a[shift + i], b[shift + i]);
            exit(1);
        }
        limited += a[shift + i] > 29204 || a[shift + i] < -29204;
    }
    if (ref.cur != fast.cur || ref.left != fast.left || memcmp(ref.bank, fast.bank, sizeof ref.bank)) {
        printf("DIFFERENT: %s, signal %d, block %u: filter history\n", what, kind, frames);
        exit(1);
    }
    compared += frames;
    free(a);
    free(b);
}

/* `total` frames in blocks of any length */
static void stream(uint32_t total, int kind, int shift, const char *what)
{
    static const uint32_t len[] = { 1, 2, 3, 5, 31, 32, 33, 255, 256, 257, 512, 1023, 1024, 4096, 0, 7 };
    uint32_t done = 0, k = 0;
    while (done < total) {
        uint32_t n = k < 16 ? len[k] : 1 + random32() % (k & 1 ? MAXF : 80);
        step(n, kind, done, shift, what);
        done += n;
        k++;
    }
}

/* presets of the app and the extremes; 0 dB = the band is not run */
static const int presets[][MP_EQ_BANDS] = {
    { 12000, 12000, 12000, 12000, 12000, 12000, 12000, 12000, 12000, 12000 },
    { -12000, -12000, -12000, -12000, -12000, -12000, -12000, -12000, -12000, -12000 },
    { 12000, -12000, 12000, -12000, 12000, -12000, 12000, -12000, 12000, -12000 },
    { 6000, 5000, 4000, 2000, 0, 0, 0, 0, 0, 0 },
    { 0, 0, 0, 0, 0, 0, 2000, 4000, 5000, 6000 },
    { 5000, 4000, 2000, 0, -2000, -1000, 1000, 3000, 4000, 4000 },
    { -3000, -2000, 0, 2000, 4000, 4000, 2000, 0, -1000, -2000 },
    { 1, -1, 1, -1, 1, -1, 1, -1, 1, -1 },
    { 0 },
};
#define PRESETS (int)(sizeof presets / sizeof *presets)

static void compare(int full)
{
    mp_eq_set s;
    int g[MP_EQ_BANDS], i, b, k, kind;
    uint32_t frames = full ? 40000 : 6000;
    ref_eq_init(&ref);
    mp_eq_init(&fast);
    for (i = 0; i < PRESETS; i++)
        for (kind = 0; kind < SIGNALS; kind++) {
            mp_eq_design(&s, 1, presets[i]);
            publish(&s, 1);
            stream(frames, kind, kind & 1, "preset");
        }
    for (b = 0; b < MP_EQ_BANDS; b++)                       /* one band alone */
        for (i = -1; i <= 1; i += 2) {
            memset(g, 0, sizeof g);
            g[b] = i * 12000;
            mp_eq_design(&s, 1, g);
            publish(&s, 1);
            stream(frames, b & 1 ? FULL : SQUARE, 0, "one band");
            stream(frames, NOISE, 1, "one band");
        }
    /* changes while playing, cross-fades included: random gains, bands coming and going, off and on */
    for (k = 0; k < (full ? 3000 : 250); k++) {
        for (b = 0; b < MP_EQ_BANDS; b++) g[b] = random32() % 3 ? (int)(random32() % 24001) - 12000 : 0;
        mp_eq_design(&s, k % 11 != 0, g);
        publish(&s, 0);
        kind = (int)(random32() % SIGNALS);
        for (i = 0; i < 4; i++) step(1 + random32() % (k % 4 ? 1200 : 40), kind, random32() % 100000, k & 1, "change");
    }
    /* coefficients the design never makes: every band hits the saturation of the 32-bit output */
    mp_eq_design(&s, 1, presets[0]);
    s.pre = 1 << 28;
    for (b = 0; b < MP_EQ_BANDS; b++) { s.c[b][0] = 1 << 30; s.c[b][3] = -(1 << 28); s.c[b][4] = 1 << 27; }
    publish(&s, 1);
    for (kind = 0; kind < SIGNALS; kind++) stream(frames, kind, 0, "saturation");
    /* long runs */
    for (i = 0; i < 3; i++) {
        mp_eq_design(&s, 1, presets[i == 2 ? 5 : i]);
        publish(&s, 1);
        stream(full ? 1000000 : 150000, i == 1 ? SQUARE : NOISE, 0, "long");
    }
}

static double seconds(void)
{
#ifdef __APPLE__
    mach_timebase_info_data_t t;
    mach_timebase_info(&t);
    return (double)mach_absolute_time() * t.numer / t.denom * 1e-9;
#else
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + 1e-9 * (double)t.tv_nsec;
#endif
}

/* ns per frame (one stereo pair) on noise at a quarter of full scale */
static double cost(int which, int bands)
{
    static int16_t in[2 * MAXF], s[2 * MAXF];
    mp_eq *e = which ? &fast : &ref;
    mp_eq_set set;
    static const int six[MP_EQ_BANDS] = { 6000, 6000, 6000, 6000, 6000, 6000, 6000, 6000, 6000, 6000 };
    int g[MP_EQ_BANDS] = { 0 }, i;
    double t0, spent = 0, best = 1e30;
    memcpy(g, six, (size_t)bands * sizeof *g);       /* a loop would become memset_pattern16, not in this SDK */
    mp_eq_design(&set, 1, g);
    publish(&set, 1);
    for (i = 0; i < 2 * MAXF; i++) in[i] = (int16_t)((int16_t)(random32() >> 16) / 4);
    while (spent < 1.0) {                       /* the best of the short runs: interruptions are left out */
        t0 = seconds();
        for (i = 0; i < 8; i++) {
            memcpy(s, in, sizeof s);
            if (which) mp_eq_process(e, s, MAXF);
            else ref_eq_process(e, s, MAXF);
        }
        t0 = seconds() - t0;
        spent += t0;
        if (t0 < best) best = t0;
    }
    return best * 1e9 / (8.0 * MAXF);
}

int main(int argc, char **argv)
{
    static const int bands[] = { 1, 5, 10 };
    double start = seconds();
    int i, v;
    compare(argc > 1 && !strcmp(argv[1], "full"));
    printf("SAME: %lld frames, output and filter history (%lld samples above the knee)\n", compared, limited);
    fflush(stdout);
    if (argc > 1 && !strcmp(argv[1], "cmp")) return 0;
    printf("compare: %.1f s\n", seconds() - start);
    for (i = 0; i < 3; i++)
        for (v = 0; v < 2; v++) {
            double ns = cost(v, bands[i]);
            printf("%2d bands %-4s %8.1f ns/frame %7.1f ns/sample %6.2f%% CPU at 44100 Hz\n", bands[i],
                   v ? "NEON" : "C", ns, ns / 2, ns * 44100 / 1e7);
            fflush(stdout);
        }
    printf("total: %.1f s\n", seconds() - start);
    return 0;
}
