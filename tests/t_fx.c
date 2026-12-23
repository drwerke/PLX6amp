/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Host tests of the equaliser and of the crossfade. The tracks are made by a fake codec: constant values, so that
 * every output sample of a fade can be predicted. */
#include "mp_eq.h"
#include "mp_player.h"
#include "mp_xfade.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define SEC MP_RATE

/* ---- equaliser ---- */

static mp_eq eq;

static void set_eq(const int *mdb, int on, int fresh)
{
    mp_eq_set s;
    mp_eq_design(&s, on, mdb);
    mp_eq_publish(&eq, &s);
    if (fresh) mp_eq_reset(&eq);
}

static void sine(int16_t *s, int frames, double hz, double amp, long from)
{
    int i;
    for (i = 0; i < frames; i++) s[2 * i] = s[2 * i + 1] = (int16_t)lround(amp * sin(2 * M_PI * hz * (from + i) / SEC));
}

/* gain in dB measured on a sine, after the filters have settled */
static double measure(double hz, double amp)
{
    static int16_t s[2 * SEC];
    double in = 0, out = 0;
    int i;
    sine(s, SEC, hz, amp, 0);
    for (i = SEC / 2; i < SEC; i++) in += (double)s[2 * i] * s[2 * i];
    mp_eq_reset(&eq);
    for (i = 0; i < SEC; i += 512) mp_eq_process(&eq, s + 2 * i, SEC - i < 512 ? (uint32_t)(SEC - i) : 512);
    for (i = SEC / 2; i < SEC; i++) {
        assert(s[2 * i] == s[2 * i + 1]);
        out += (double)s[2 * i] * s[2 * i];
    }
    return 10 * log10(out / in);
}

static int16_t noise_sample(void)
{
    static uint32_t x = 2463534242u;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return (int16_t)(x >> 16);
}

static void eq_response_tests(void)
{
    int b, i, g[MP_EQ_BANDS];
    mp_eq_set s;
    double worst = 0;
    for (b = 0; b < MP_EQ_BANDS; b++)
        for (i = -1; i <= 1; i += 2) {
            double pre, hz = mp_eq_freq[b], far = b < 5 ? hz * 16 : hz / 16;
            memset(g, 0, sizeof g);
            g[b] = i * 12000;
            mp_eq_design(&s, 1, g);
            pre = 20 * log10((double)s.pre / (1 << 28));
            /* the band itself: +-12 dB; four octaves away: nothing */
            assert(fabs(mp_eq_response(&s, hz) - pre - i * 12.0) < 0.05);
            assert(fabs(mp_eq_response(&s, far) - pre) < 0.5);
            assert(i < 0 ? pre == 0 : fabs(pre + 12) < 0.1);
            set_eq(g, 1, 1);
            {
                double probe[3];
                int k;
                probe[0] = hz; probe[1] = hz > 8000 ? hz / 2 : hz * 1.5; probe[2] = far;
                for (k = 0; k < 3; k++) {
                    double e = fabs(measure(probe[k], 6000) - mp_eq_response(&s, probe[k]));
                    if (e > worst) worst = e;
                }
            }
        }
    fprintf(stderr, "  eq: measured against designed response, worst %.3f dB\n", worst);
    assert(worst < 0.05);
    /* a quiet low note with the lowest band moved: rounding noise stays below one step */
    memset(g, 0, sizeof g);
    g[0] = -6000;
    set_eq(g, 1, 1);
    mp_eq_design(&s, 1, g);
    assert(fabs(measure(31, 100) - mp_eq_response(&s, 31)) < 0.1);
}

static void eq_identity_tests(void)
{
    int g[MP_EQ_BANDS] = { 0 }, i, k;
    static int16_t a[2 * 8192], b[2 * 8192];
    for (i = 0; i < 2 * 8192; i++) a[i] = b[i] = noise_sample();
    mp_eq_init(&eq);
    mp_eq_process(&eq, a, 8192);                      /* never set */
    assert(!memcmp(a, b, sizeof a));
    set_eq(g, 1, 1);                                  /* on, flat */
    mp_eq_process(&eq, a, 8192);
    assert(!memcmp(a, b, sizeof a));
    for (k = 0; k < MP_EQ_BANDS; k++) g[k] = 6000;
    set_eq(g, 0, 1);                                  /* off, whatever the sliders say */
    mp_eq_process(&eq, a, 8192);
    assert(!memcmp(a, b, sizeof a) && !eq.cost_frames);
    /* on, then off while playing: after the cross-fade the samples are the original ones again */
    set_eq(g, 1, 0);
    mp_eq_process(&eq, a, 8192);
    assert(memcmp(a, b, sizeof a));
    set_eq(g, 0, 0);
    memcpy(a, b, sizeof a);
    mp_eq_process(&eq, a, 8192);
    assert(!memcmp(a + 2 * MP_EQ_FADE, b + 2 * MP_EQ_FADE, sizeof a - 4 * MP_EQ_FADE));
}

/* the same cascade in floating point: what the fixed-point one must give, limiter included */
static void eq_saturation_test(void)
{
    enum { N = SEC };
    static int16_t s[2 * N], in[N];
    static double ref[N];
    mp_eq_set set;
    int g[MP_EQ_BANDS], i, b, k, worst = 0;
    for (k = 0; k < 3; k++) {
        for (b = 0; b < MP_EQ_BANDS; b++) g[b] = k == 0 ? 12000 : k == 1 ? (b & 1 ? 12000 : -12000) : b < 3 ? 12000 : 0;
        for (i = 0; i < N; i++) {
            in[i] = i < N / 3 ? noise_sample() : i < 2 * N / 3 ? (int16_t)((i / 700) & 1 ? 32767 : -32768)
                    : (int16_t)lround(32767 * sin(2 * M_PI * 45.0 * i / SEC));
            s[2 * i] = s[2 * i + 1] = in[i];
        }
        set_eq(g, 1, 1);
        mp_eq_design(&set, 1, g);
        for (i = 0; i < N; i++) ref[i] = in[i] * (double)set.pre / (1 << 28);
        for (b = 0; b < MP_EQ_BANDS; b++) {
            double c[5], x1 = 0, x2 = 0, y1 = 0, y2 = 0;
            if (!(set.bands & 1u << b)) continue;
            for (i = 0; i < 5; i++) c[i] = (double)set.c[b][i] / (1 << 28);
            for (i = 0; i < N; i++) {
                double x = ref[i], y = c[0] * x + c[1] * x1 + c[2] * x2 - c[3] * y1 - c[4] * y2;
                x2 = x1; x1 = x; y2 = y1; y1 = y; ref[i] = y;
            }
        }
        for (i = 0; i < N; i += 1024) mp_eq_process(&eq, s + 2 * i, N - i < 1024 ? (uint32_t)(N - i) : 1024);
        for (i = 0; i < N; i++) {
            int e = abs(s[2 * i] - mp_gain_shape((int32_t)lround(ref[i]), 1));
            if (e > worst) worst = e;
        }
    }
    fprintf(stderr, "  eq: fixed against floating point on full-scale material, worst %d LSB\n", worst);
    assert(worst <= 2);
}

/* settings changed while a tone plays: no step larger than the tone's own, and the tail dies to exact silence */
static void eq_change_test(void)
{
    static int16_t s[2 * 4096];
    int g[MP_EQ_BANDS] = { 0 }, i, k, last = 0, step, biggest = 0;
    long at = 0;
    mp_eq_init(&eq);
    for (k = 0; k < 200; k++) {
        if (k % 3 == 0) {
            int b, on = k % 21 != 0;
            for (b = 0; b < MP_EQ_BANDS; b++) g[b] = ((k + b * 5) % 25 - 12) * 1000;
            set_eq(g, on, 0);
        }
        sine(s, 700, 997, 5000, at);
        at += 700;
        mp_eq_process(&eq, s, 700);
        for (i = 0; i < 700; i++) {
            step = abs(s[2 * i] - last);
            if (k > 0 && step > biggest) biggest = step;
            last = s[2 * i];
        }
    }
    fprintf(stderr, "  eq: largest step while changing %d (tone alone: %d)\n", biggest, (int)(5000 * 2 * M_PI * 997 / SEC));
    assert(biggest < 5000 * 2 * M_PI * 997 / SEC * 1.15);       /* the tone never gets louder than the input here */
    for (k = 0; k < MP_EQ_BANDS; k++) g[k] = 12000;
    set_eq(g, 1, 1);
    for (i = 0; i < 2 * 4096; i++) s[i] = noise_sample();
    mp_eq_process(&eq, s, 4096);
    for (k = 0; k < 40; k++) { memset(s, 0, sizeof s); mp_eq_process(&eq, s, 4096); }
    for (i = 0; i < 2 * 4096; i++) assert(!s[i]);
}

/* ---- crossfade ---- */

typedef struct {
    int value;                  /* constant sample */
    long frames;
    long long dur_ms;           /* announced; 0 = as long as it is */
    int skip, broken, gate;     /* resolver refuses; read fails halfway; the first read waits for `open_gate` */
    double gain_db;
} track;

typedef struct { const track *t; long done; } fake;

static track T[8];
static int order[8], norder, allow_fade, open_gate, resolving;

static void *f_open(mp_stream *s, int *rate)
{
    fake *f = calloc(1, sizeof *f);
    f->t = &T[resolving];
    *rate = SEC;
    return f;
}

static int f_read(void *v, int16_t *out, int frames)
{
    fake *f = v;
    long left = f->t->frames - f->done;
    int i;
    while (f->t->gate && !__atomic_load_n(&open_gate, __ATOMIC_ACQUIRE)) usleep(1000);
    if (f->t->broken && f->done >= f->t->frames / 8) return -1;
    if (frames > left) frames = (int)left;
    for (i = 0; i < 2 * frames; i++) out[i] = (int16_t)f->t->value;
    f->done += frames;
    return frames;
}

static void f_close(void *v) { free(v); }
static int f_seek(void *v, long long ms) { ((fake *)v)->done = ms * SEC / 1000; return 1; }
static const mp_codec fake_codec = { f_open, f_read, f_close, f_seek, NULL };

static int resolve(void *ctx, int item, long long ms, int attempt, mp_track *out, int *cancel)
{
    if (T[item].skip) return -1;
    resolving = item;
    strcpy(out->url, "file:/dev/null");
    out->codec = &fake_codec;
    out->duration_ms = T[item].dur_ms ? T[item].dur_ms : T[item].frames * 1000 / SEC;
    if (T[item].gain_db != 0) { out->rg.have = MP_RG_TRACK_GAIN; out->rg.track_mdb = (int)(T[item].gain_db * 1000); }
    return 1;
}

static int next(void *ctx, int item)
{
    int i;
    for (i = 0; i + 1 < norder; i++) if (order[i] == item) return order[i + 1];
    return -1;
}

static int allow(void *ctx, int from, int to) { return allow_fade; }

static mp_player *p;
static int16_t *got;
static long ngot;
static int switched_at = -1;
static long long switched_pos;

static void queue(int a, int b, int c)
{
    norder = 0;
    order[norder++] = a;
    if (b >= 0) order[norder++] = b;
    if (c >= 0) order[norder++] = c;
}

static void tracks(void)
{
    memset(T, 0, sizeof T);
    T[0].value = 12000; T[0].frames = 8 * SEC;
    T[1].value = -7000; T[1].frames = 7 * SEC;
    T[2].value = 3000; T[2].frames = 6 * SEC;
    allow_fade = 1; open_gate = 0;
    queue(0, 1, -1);
}

static void settle(void)        /* decoding done, or waiting on something: the buffer stops growing */
{
    mp_status s;
    uint32_t last = 0;
    int same = 0;
    while (same < 15) {
        usleep(10000);
        mp_player_status(p, &s);
        same = s.buffered_ms == last && !s.opening ? same + 1 : 0;
        last = s.buffered_ms;
    }
}

static void start(int fade_ms, long long at_ms)
{
    if (p) mp_player_free(p);
    p = mp_player_new(NULL, resolve, next, NULL, 1u << 21, 100);
    mp_player_set_crossfade(p, fade_ms, allow);
    free(got);
    got = calloc(40 * SEC, 2 * sizeof *got);
    ngot = 0; switched_at = -1;
    assert(mp_player_start(p, order[0], at_ms));
}

/* renders `frames` (-1 = to the end), keeping what was played */
static void play(long frames)
{
    int16_t block[1024];
    mp_status s;
    while (frames) {
        int n = frames < 0 || frames > 512 ? 512 : (int)frames, have;
        mp_player_status(p, &s);
        if (s.finished || mp_player_slept(p)) break;
        have = (int)(s.buffered_ms * (long long)SEC / 1000);
        if (s.item >= 0 && s.item != order[0] && switched_at < 0) { switched_at = (int)ngot; switched_pos = s.position_ms; }
        if (s.buffering && have < SEC / 5) { usleep(5000); if (frames < 0) continue; }
        mp_player_render(p, block, n);
        if (s.finished) break;
        assert(ngot + n <= 40 * SEC);
        memcpy(got + 2 * ngot, block, (size_t)n * 4);
        ngot += n;
        if (frames > 0) frames -= n;
    }
}

/* the output without the silence after the end */
static long length(void)
{
    long n = ngot;
    while (n && !got[2 * n - 1] && !got[2 * n - 2]) n--;
    return n;
}

static void expect_run(long from, long n, int v)
{
    long i;
    for (i = from; i < from + n; i++)
        if (got[2 * i] != v || got[2 * i + 1] != v) {
            fprintf(stderr, "frame %ld: %d %d, expected %d\n", i, got[2 * i], got[2 * i + 1], v);
            assert(0);
        }
}

/* a then b one after the other, untouched */
#define expect_joined(a, la, b, lb) expect_joined_at(__LINE__, a, la, b, lb)
static void expect_joined_at(int line, int a, long la, int b, long lb)
{
       if (length() != la + lb) fprintf(stderr, "line %d: length %ld, expected %ld\n", line, length(), la + lb);
    assert(length() == la + lb);
    expect_run(0, la, a);
    expect_run(la, lb, b);
}

static void expect_faded(int a, long la, int b, long lb, long n)
{
    long i;
    if (length() != la + lb - n) fprintf(stderr, "length %ld, expected %ld (fade %ld)\n", length(), la + lb - n, n);
    assert(length() == la + lb - n);
    expect_run(0, la - n, a);
    for (i = 0; i < n; i++) {
        int32_t wa, wb;
        int v;
        mp_xfade_curve((uint32_t)i, (uint32_t)n, &wa, &wb);
        v = (int)(((int64_t)a * wa + (int64_t)b * wb + 16384) >> 15);
        expect_run(la - n + i, 1, v);
    }
    expect_run(la, lb - n, b);
}

static void curve_test(void)
{
    uint32_t i, n = 2 * SEC;
    int32_t a, b, pa = 1 << 30, pb = -1;
    for (i = 0; i < n; i++) {
        mp_xfade_curve(i, n, &a, &b);
        assert(a <= pa && b >= pb);
        assert(fabs(((double)a * a + (double)b * b) / (32768.0 * 32768.0) - 1) < 0.001);    /* constant power */
        pa = a; pb = b;
    }
    mp_xfade_curve(0, n, &a, &b);
    assert(a == 32768 && b == 0);
}

static void fade_tests(void)
{
    const long A = 8 * SEC, B = 7 * SEC, N = 2 * SEC;
    mp_status s;

    tracks(); start(0, 0); settle(); play(-1);
    expect_joined(12000, A, -7000, B);

    tracks(); start(2000, 0); settle(); play(-1);
    expect_faded(12000, A, -7000, B, N);
    /* the track, and with it progress and scrobbling, changes in the middle of the fade */
    assert(labs((long)switched_at - (A - N / 2)) <= 512);
    assert(llabs(switched_pos - (1000 + (switched_at - (A - N / 2)) * 1000 / SEC)) <= 2);

    tracks(); allow_fade = 0; start(2000, 0); settle(); play(-1);          /* consecutive album tracks */
    expect_joined(12000, A, -7000, B);

    tracks(); queue(0, -1, -1); start(2000, 0); settle(); play(-1);        /* end of the queue: no fade out */
    assert(length() == A);
    expect_run(0, A, 12000);

    tracks(); queue(0, 0, -1); order[1] = 0; norder = 1;                   /* repeat one is never faded */
    start(2000, 0); settle(); play(-1);
    assert(length() == A);

    /* short tracks: half of it at most; under a second, none */
    tracks(); T[1].frames = 3 * SEC; start(12000, 0); settle(); play(-1);
    expect_faded(12000, A, -7000, 3 * SEC, 3 * SEC / 2);
    tracks(); T[1].frames = 3 * SEC / 2; start(12000, 0); settle(); play(-1);
    expect_joined(12000, A, -7000, 3 * SEC / 2);
    tracks(); T[1].frames = 3 * SEC; T[1].dur_ms = 30000; start(12000, 0); settle(); play(-1);   /* shorter than said */
    expect_faded(12000, A, -7000, 3 * SEC, 3 * SEC / 2);

    /* a track in the middle of a fade on both sides */
    tracks(); queue(0, 1, 2); start(2000, 0); settle(); play(-1);
    assert(length() == A + B + 6 * SEC - 2 * N);
    expect_run(A, B - 2 * N, -7000);
    expect_run(A + B - N, 6 * SEC - N, 3000);

    /* a refused and a broken track */
    tracks(); queue(0, 1, 2); T[1].skip = 1; start(2000, 0); settle(); play(-1);
    expect_faded(12000, A, 3000, 6 * SEC, N);
    tracks(); T[1].broken = 1; start(2000, 0); settle(); play(-1);         /* fails while being collected */
    assert(length() > A);
    expect_run(0, A, 12000);

    /* seek (next / previous are a new start too): the fade fits in what is left, or there is none */
    tracks(); start(12000, 3000); settle(); play(-1);
    expect_faded(12000, 5 * SEC, -7000, B, 7 * SEC / 2);
    tracks(); start(12000, 5000); settle(); play(-1);
    expect_joined(12000, 3 * SEC, -7000, B);

    /* slow network: the next track arrives when little is left, so it follows as it is, without any gap */
    tracks(); T[1].gate = 1; start(2000, 0); settle(); play(A - 2 * SEC);
    __atomic_store_n(&open_gate, 1, __ATOMIC_RELEASE); settle(); play(-1);
    expect_joined(12000, A, -7000, B);

    /* pause: nothing is rendered for a while, the fade is the same */
    tracks(); start(2000, 0); settle(); play(3 * SEC); usleep(100000); play(-1);
    expect_faded(12000, A, -7000, B, N);

    /* "end of the track" chosen when the fade is already prepared: it is undone, nothing of the next one is heard */
    tracks(); start(2000, 0); settle(); play(SEC);
    mp_player_stop_after_track(p, 1); settle(); play(-1);
    assert(mp_player_slept(p) && length() == A);
    expect_run(0, A, 12000);
    mp_player_status(p, &s);
    assert(s.item == 1 && s.position_ms == 0);
    ngot = A;                                   /* drop the silence of the pause */
    mp_player_stop_after_track(p, 0); play(-1);
    expect_joined(12000, A, -7000, B);

    /* the queue changes after the fade was prepared: undone and done again with the new track */
    tracks(); start(2000, 0); settle(); play(SEC);
    queue(0, 2, -1); mp_player_reschedule(p); settle(); play(-1);
    expect_faded(12000, A, 3000, 6 * SEC, N);
    /* the order changes so that the two are now consecutive album tracks */
    tracks(); start(2000, 0); settle(); play(SEC);
    allow_fade = 0; mp_player_reschedule(p); settle(); play(-1);
    expect_joined(12000, A, -7000, B);
    /* switched off, and on again, while playing */
    tracks(); start(2000, 0); settle(); play(SEC);
    mp_player_set_crossfade(p, 0, allow); settle(); play(SEC);
    mp_player_set_crossfade(p, 2000, allow); settle(); play(-1);
    expect_faded(12000, A, -7000, B, N);
    /* too late to change: the fade already being heard goes on */
    tracks(); start(2000, 0); settle(); play(A - N / 2 - SEC / 4);
    queue(0, 2, -1); mp_player_reschedule(p); settle(); play(-1);
    expect_run(0, A - N, 12000);
    assert(length() >= A + B - N);
    /* a track added once decoding had finished */
    tracks(); queue(0, -1, -1); start(2000, 0); settle(); play(SEC);
    queue(0, 1, -1); mp_player_reschedule(p); settle(); play(-1);
    expect_faded(12000, A, -7000, B, N);
}

/* each side keeps its own volume-levelling gain, also inside the fade */
static void fade_gain_tests(void)
{
    const long A = 8 * SEC, B = 7 * SEC, N = 2 * SEC;
    mp_gain_cfg cfg = { MP_GAIN_TRACK, 0, 0, 0 };
    int ga, gb, a, b;
    tracks(); T[0].gain_db = -6; T[1].gain_db = -12;
    ga = (int)lround(4096 * pow(10, -6 / 20.0)); gb = (int)lround(4096 * pow(10, -12 / 20.0));
    a = (12000 * ga + 2048) >> 12; b = (-7000 * gb + 2048) >> 12;
    if (p) mp_player_free(p);
    p = mp_player_new(NULL, resolve, next, NULL, 1u << 21, 100);
    mp_player_set_crossfade(p, 2000, allow);
    mp_player_set_gain(p, &cfg, NULL);
    ngot = 0; switched_at = -1;
    memset(got, 0, 40 * SEC * 4);
    assert(mp_player_start(p, 0, 0));
    settle(); play(SEC);
    mp_player_set_gain(p, &cfg, NULL);               /* the fade must not get the gain a second time */
    play(-1);
    expect_faded(a, A, b, B, N);
    /* two loud tracks in phase: bent below full scale, never wrapped, and joined smoothly to both sides */
    tracks(); T[0].value = T[1].value = 30000;
    start(2000, 0); settle(); play(-1);
    {
        long i;
        for (i = 0; i < A + B - N; i++)
            if (got[2 * i] < 29999) { fprintf(stderr, "frame %ld: %d\n", i, got[2 * i]); assert(0); }
        for (i = 1; i < A + B - N; i++) assert(abs(got[2 * i] - got[2 * i - 2]) < 8);
    }
}

int fx_main(void)
{
    eq_identity_tests();
    eq_response_tests();
    eq_saturation_test();
    eq_change_test();
    curve_test();
    fade_tests();
    fade_gain_tests();
    mp_player_free(p);
    p = NULL;
    free(got);
    got = NULL;
    puts("fx ok");
    return 0;
}

/* cost on this computer: not a measure of the phone */
int fx_bench(void)
{
    static int16_t s[2 * 4096];
    int g[MP_EQ_BANDS], i, k;
    mp_status st;
    mp_eq_init(&eq);
    for (i = 0; i < MP_EQ_BANDS; i++) g[i] = 6000;
    set_eq(g, 1, 1);
    for (k = 0; k < 1300; k++) {                          /* about two minutes of audio */
        for (i = 0; i < 2 * 4096; i++) s[i] = (int16_t)(noise_sample() / 4);
        mp_eq_process(&eq, s, 4096);
    }
    printf("eq, 10 bands stereo: %.3f%% of real time\n", eq.cost_ns / 1e7 / (eq.cost_frames / (double)SEC));
    tracks(); T[0].frames = T[1].frames = 15 * SEC;
    got = NULL;
    start(12000, 0); settle();
    mp_player_status(p, &st);
    printf("crossfade of 12 s: %.1f ms to mix (%u fade)\n", st.mix_us / 1000.0, st.fades);
    mp_player_free(p);
    p = NULL;
    free(got);
    return 0;
}
