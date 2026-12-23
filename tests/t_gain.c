/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Host tests of the volume levelling and of the sleep fade. */
#include "mp_flac.h"
#include "mp_gain.h"
#include "mp_player.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static mp_rg tag(const char *s)
{
    mp_rg r;
    memset(&r, 0, sizeof r);
    mp_rg_comment(&r, s, strlen(s));
    return r;
}

static void tag_tests(void)
{
    static const char *const bad[] = { "REPLAYGAIN_TRACK_GAIN=", "REPLAYGAIN_TRACK_GAIN=dB", "REPLAYGAIN_TRACK_GAIN=abc",
        "REPLAYGAIN_TRACK_GAIN=--3 dB", "REPLAYGAIN_TRACK_GAIN=3 dBx", "REPLAYGAIN_TRACK_GAIN=999 dB",
        "REPLAYGAIN_TRACK_GAIN=nan", "REPLAYGAIN_TRACK_GAIN=1e3", "REPLAYGAIN_TRACK_PEAK=0", "REPLAYGAIN_TRACK_PEAK=-0.5",
        "REPLAYGAIN_TRACK_PEAK=99999999999999999999", "REPLAYGAIN_TRACK_GAIN", "REPLAYGAIN=1", "TITLE=-3 dB", "", "=" };
    size_t i;
    mp_rg r, o;
    r = tag("REPLAYGAIN_TRACK_GAIN=-6.48 dB");
    assert(r.have == MP_RG_TRACK_GAIN && r.track_mdb == -6480);
    r = tag("replaygain_album_gain= +2,5dB ");
    assert(r.have == MP_RG_ALBUM_GAIN && r.album_mdb == 2500);
    r = tag("Replaygain_Track_Peak=0.988553");
    assert(r.have == MP_RG_TRACK_PEAK && fabs(r.track_peak - 0.988553) < 1e-6);
    r = tag("REPLAYGAIN_ALBUM_PEAK=1.023");
    assert(r.have == MP_RG_ALBUM_PEAK);
    for (i = 0; i < sizeof bad / sizeof *bad; i++) assert(!tag(bad[i]).have);
    memset(&r, 0, sizeof r);
    mp_rg_comment(&r, "REPLAYGAIN_TRACK_GAIN=-6", 23);       /* not NUL terminated: only `n` bytes count */
    assert(r.track_mdb == -0 || !r.have);
    r = tag("REPLAYGAIN_TRACK_GAIN=-1");
    o = tag("REPLAYGAIN_TRACK_GAIN=-9");
    o.have |= MP_RG_ALBUM_GAIN; o.album_mdb = -7000;
    mp_rg_merge(&r, &o);
    assert(r.track_mdb == -1000 && r.album_mdb == -7000);    /* the file wins over the server */
}

static size_t frame(uint8_t *p, const char *id, const uint8_t *body, size_t n, int v4)
{
    memcpy(p, id, 4);
    p[4] = 0; p[5] = 0;
    if (v4) { p[6] = (uint8_t)(n >> 7 & 127); p[7] = (uint8_t)(n & 127); }
    else { p[6] = (uint8_t)(n >> 8); p[7] = (uint8_t)n; }
    p[8] = p[9] = 0;
    memcpy(p + 10, body, n);
    return n + 10;
}

/* MPEG-1 layer III stereo frame with a LAME tag */
static void lame_frame(uint8_t *p, unsigned radio, unsigned audiophile, uint32_t peak)
{
    uint8_t *q = p + 36, *l;
    memset(p, 0, 256);
    p[0] = 0xff; p[1] = 0xfb; p[2] = 0x90; p[3] = 0x00;
    memcpy(q, "Info", 4);
    q[7] = 0x0f;
    l = q + 8 + 4 + 4 + 100 + 4;
    memcpy(l, "LAME3.100", 9);
    l[11] = (uint8_t)(peak >> 24); l[12] = (uint8_t)(peak >> 16); l[13] = (uint8_t)(peak >> 8); l[14] = (uint8_t)peak;
    l[15] = (uint8_t)(radio >> 8); l[16] = (uint8_t)radio;
    l[17] = (uint8_t)(audiophile >> 8); l[18] = (uint8_t)audiophile;
}

static mp_rgscan scan(const uint8_t *p, size_t n, size_t step)
{
    mp_rgscan s;
    size_t i;
    mp_rgscan_init(&s);
    for (i = 0; i < n; i += step) mp_rgscan_push(&s, p + i, n - i < step ? n - i : step);
    return s;
}

static void mp3_tests(void)
{
    static uint8_t file[20000], art[5000];
    static const uint8_t latin[] = "\0replaygain_track_gain\0-7.20 dB";
    static const uint8_t utf16[] = { 1, 0xff, 0xfe, 'R',0,'E',0,'P',0,'L',0,'A',0,'Y',0,'G',0,'A',0,'I',0,'N',0,'_',0,'A',0,'L',0,
        'B',0,'U',0,'M',0,'_',0,'G',0,'A',0,'I',0,'N',0, 0,0, 0xff, 0xfe, '-',0,'5',0 };
    size_t n, at, step;
    int v4;
    mp_rgscan s;
    for (v4 = 0; v4 < 2; v4++) {
        memcpy(file, "ID3", 3);
        file[3] = v4 ? 4 : 3; file[4] = file[5] = 0;
        at = 10;
        at += frame(file + at, "APIC", art, sizeof art, v4);           /* large frames are skipped */
        at += frame(file + at, "TXXX", latin, sizeof latin - 1, v4);
        at += frame(file + at, "TXXX", utf16, sizeof utf16, v4);
        memset(file + at, 0, 300);                                     /* padding */
        at += 300;
        n = at - 10;
        file[6] = 0; file[7] = (uint8_t)(n >> 14 & 127); file[8] = (uint8_t)(n >> 7 & 127); file[9] = (uint8_t)(n & 127);
        /* LAME: radio -3.0 (must not override the text tag), audiophile +1.5 (the text tag is there too), peak 0.5 */
        lame_frame(file + at, 0x2000 | 0x0c00 | 0x200 | 30, 0x4000 | 0x0c00 | 15, 1u << 22);
        for (step = 1; step < 9000; step = step * 7 + 1) {
            s = scan(file, at + 256, step);
            assert(s.rg.track_mdb == -7200 && s.rg.album_mdb == -5000);
            assert((s.rg.have & MP_RG_TRACK_PEAK) && s.rg.track_peak == 0.5f);
        }
    }
    lame_frame(file, 0x2000 | 0x0c00 | 0x200 | 64, 0x4000 | 0x0c00 | 15, 0);      /* no ID3 at all */
    s = scan(file, 256, 3);
    assert(s.rg.have == (MP_RG_TRACK_GAIN | MP_RG_ALBUM_GAIN) && s.rg.track_mdb == -6400 && s.rg.album_mdb == 1500);
    lame_frame(file, 0, 0, 0);
    s = scan(file, 256, 256);
    assert(!s.rg.have);
    /* garbage, truncated and absurd sizes: no crash, nothing found */
    memcpy(file, "ID3\3\0\0\x7f\x7f\x7f\x7f", 10);
    memcpy(file + 10, "TXXX\xff\xff\xff\xff\0\0", 10);
    s = scan(file, 5000, 11);
    assert(!s.rg.have);
    srand(5);
    for (v4 = 0; v4 < 3000; v4++) {
        for (n = 0; n < 600; n++) file[n] = (uint8_t)rand();
        if (v4 & 1) { memcpy(file, "ID3\3\0\0\0\0\4\0", 10); memcpy(file + 10, "TXXX\0\0\0", 7); }
        scan(file, (size_t)(rand() % 600), (size_t)(1 + rand() % 50));
    }
}

static size_t block(uint8_t *p, int type, int last, const void *body, size_t n)
{
    p[0] = (uint8_t)(type | last << 7); p[1] = (uint8_t)(n >> 16); p[2] = (uint8_t)(n >> 8); p[3] = (uint8_t)n;
    if (body) memcpy(p + 4, body, n); else memset(p + 4, 0, n);
    return n + 4;
}

static void flac_head_tests(void)
{
    static uint8_t f[300000];
    static const char vc[] = "\1\0\0\0v\1\0\0\0\x18\0\0\0REPLAYGAIN_TRACK_GAIN=-4";
    long long next;
    size_t at, i;
    mp_rg r;
    memcpy(f, "fLaC", 4);
    at = 4 + block(f + 4, 0, 0, NULL, 34);
    at += block(f + at, 4, 1, vc, sizeof vc - 1);
    memset(&r, 0, sizeof r);
    assert(mp_rg_flac_head(f, at, 0, &r, &next) == 1 && r.track_mdb == -4000);
    /* artwork before the comments: a second read at the right place */
    at = 4 + block(f + 4, 0, 0, NULL, 34);
    at += block(f + at, 6, 0, NULL, 200000);
    i = at;
    at += block(f + at, 4, 1, vc, sizeof vc - 1);
    memset(&r, 0, sizeof r);
    assert(mp_rg_flac_head(f, MP_RG_HEAD, 0, &r, &next) == 0 && next == (long long)i && !r.have);
    assert(mp_rg_flac_head(f + next, at - i, next, &r, &next) == 1 && r.track_mdb == -4000);
    assert(mp_rg_flac_head((const uint8_t *)"OggSxxxxxxxxxxxx", 16, 0, &r, &next) == 1);
    /* every truncation and random damage: no read out of bounds (ASan) */
    at = 4 + block(f + 4, 0, 0, NULL, 34);
    at += block(f + at, 4, 1, vc, sizeof vc - 1);
    for (i = 0; i <= at; i++) {
        uint8_t *c = malloc(i ? i : 1);
        memcpy(c, f, i);
        mp_rg_flac_head(c, i, 0, &r, &next);
        free(c);
    }
    srand(9);
    for (i = 0; i < 3000; i++) {
        uint8_t *c = malloc(at);
        memcpy(c, f, at);
        c[rand() % at] = (uint8_t)rand();
        c[rand() % at] = 0xff;
        mp_rg_flac_head(c, at, 0, &r, &next);
        free(c);
    }
}

static void choice_tests(void)
{
    mp_gain_cfg c = { MP_GAIN_TRACK, 0, -6000, 0 };
    mp_rg r, none;
    memset(&none, 0, sizeof none);
    r = none;
    r.have = 15; r.track_mdb = -6020; r.album_mdb = -12041; r.track_peak = 1.0f; r.album_peak = 0.5f;
    assert(mp_gain_target(&c, &r, 1) == 2048);
    c.mode = MP_GAIN_ALBUM;
    assert(mp_gain_target(&c, &r, 0) == 1024);
    c.mode = MP_GAIN_AUTO;
    assert(mp_gain_target(&c, &r, 0) == 2048 && mp_gain_target(&c, &r, 1) == 1024);
    c.mode = MP_GAIN_OFF;
    assert(mp_gain_target(&c, &r, 1) == MP_GAIN_UNITY && mp_gain_target(&c, &none, 0) == MP_GAIN_UNITY);
    /* the peak limits the boost */
    c.mode = MP_GAIN_TRACK; c.preamp_mdb = 12000;
    assert(mp_gain_target(&c, &r, 0) == MP_GAIN_UNITY);
    c.mode = MP_GAIN_ALBUM;
    assert(mp_gain_target(&c, &r, 0) == 4077);               /* -0.04 dB asked, under the 8192 of the peak */
    c.preamp_mdb = 60000;
    assert(mp_gain_target(&c, &r, 0) == 8192);
    /* boost without a peak: limiter */
    r.have = MP_RG_TRACK_GAIN; r.track_mdb = 3000; c.preamp_mdb = 0; c.mode = MP_GAIN_TRACK;
    assert(mp_gain_target(&c, &r, 0) & MP_GAIN_LIMIT);
    /* only one of the two present: it is used */
    c.mode = MP_GAIN_ALBUM; r.track_mdb = -6020;
    assert(mp_gain_target(&c, &r, 1) == 2048);
    /* no data: the neutral gain, plus the preamp */
    c.untagged_mdb = 0;
    assert(mp_gain_target(&c, &none, 0) == MP_GAIN_UNITY);
    c.untagged_mdb = -6020;
    assert(mp_gain_target(&c, &none, 0) == 2048);
    /* no data ever met: untagged tracks stay at 0 dB, whatever the level chosen for them */
    c.neutral = 1;
    assert(mp_gain_target(&c, &none, 0) == MP_GAIN_UNITY);
    c.preamp_mdb = -6020;
    assert(mp_gain_target(&c, &none, 0) == 2048);

    assert(mp_gain_in_album(0, "7", 3, "7", 2, NULL, 0));
    assert(mp_gain_in_album(0, "7", 1, NULL, 0, "7", 2));
    assert(mp_gain_in_album(0, "7", 1, "7", 12, "7", 2));    /* second disc */
    assert(!mp_gain_in_album(1, "7", 3, "7", 2, "7", 4));    /* shuffle */
    assert(!mp_gain_in_album(0, "7", 3, "8", 2, "8", 4));
    assert(!mp_gain_in_album(0, "7", 3, "7", 9, "7", 1));    /* same album, not in order */
    assert(!mp_gain_in_album(0, "7", 3, NULL, 0, NULL, 0));
    assert(!mp_gain_in_album(0, "", 0, "", 0, "", 0));
}

#define N 60000
static void fill(int16_t *s)
{
    int i;
    for (i = 0; i < N; i++) s[i] = (int16_t)(i % 3 == 0 ? 32767 : i % 3 == 1 ? -32768 : (i * 37) % 65536 - 32768);
}

static int16_t scaled(int16_t x, int q)
{
    int32_t v = ((int32_t)x * q + 2048) >> 12;
    return (int16_t)(v > 32767 ? 32767 : v < -32768 ? -32768 : v);
}

/* applies in blocks of odd sizes, as the audio unit might */
static void run(mp_gain *g, int16_t *s, uint32_t from, uint32_t n)
{
    static const uint32_t sizes[] = { 2, 1022, 8192, 30, 4096 };
    uint32_t i = 0, k = 0;
    while (i < n) {
        uint32_t c = sizes[k++ % 5];
        if (c > n - i) c = n - i;
        mp_gain_apply(g, s + from + i, c, from + i);
        i += c;
    }
}

static void apply_tests(void)
{
    static int16_t a[N], b[N];
    static mp_gain g;
    int i, prev, q;

    /* neutral gain: the samples are identical */
    fill(a); fill(b);
    mp_gain_init(&g);
    assert(mp_gain_add(&g, 0, MP_GAIN_UNITY, 1));
    run(&g, a, 0, N);
    assert(!memcmp(a, b, sizeof a));

    /* exact value, and the switch at the exact sample */
    mp_gain_init(&g);
    assert(mp_gain_add(&g, 0, 2048, 1) && mp_gain_add(&g, 12346, 1000, 1) && mp_gain_add(&g, 12348, MP_GAIN_UNITY, 1));
    fill(a);
    run(&g, a, 0, N);
    for (i = 0; i < N; i++) assert(a[i] == scaled(b[i], i < 12346 ? 2048 : i < 12348 ? 1000 : 4096));

    /* a change of setting is a ramp: monotonic, no jump, ends at the new value */
    mp_gain_init(&g);
    mp_gain_add(&g, 0, MP_GAIN_UNITY, 1);
    for (i = 0; i < N; i++) a[i] = 16000;
    mp_gain_apply(&g, a, 1000, 0);
    mp_gain_set(&g, 0, 1024);
    run(&g, a, 1000, N - 1000);
    for (i = 1, prev = a[0]; i < N; i++) { assert(a[i] <= prev && prev - a[i] <= 4); prev = a[i]; }    /* one Q12 step */
    assert(a[999] == 16000 && a[N - 1] == 4000 && a[1000 + 22000] > 4000);

    /* boost with unknown peak: the limiter, monotonic and never at full scale */
    mp_gain_init(&g);
    mp_gain_add(&g, 0, 0xffff | MP_GAIN_LIMIT, 1);
    for (i = 0; i < 4000; i += 2) a[i] = a[i + 1] = (int16_t)(i * 8);
    mp_gain_apply(&g, a, 4000, 0);
    for (i = 2; i < 4000; i++) assert(a[i] >= a[i - 2] && a[i] < 32767);
    for (i = 0; i < 4000; i += 2) a[i] = -32768, a[i + 1] = 100;
    mp_gain_apply(&g, a, 4000, 4000);
    assert(a[0] > -32767 && a[0] < -32000 && a[1] == scaled(100, 0xffff));

    /* boost with a known peak: nothing reaches beyond it */
    {
        mp_gain_cfg c = { MP_GAIN_TRACK, 15000, 0, 0 };
        mp_rg r;
        memset(&r, 0, sizeof r);
        r.have = MP_RG_TRACK_GAIN | MP_RG_TRACK_PEAK; r.track_mdb = 9000; r.track_peak = 8001 / 32768.0f;
        q = mp_gain_target(&c, &r, 0);
        assert(!(q & MP_GAIN_LIMIT) && q > 16000);
        for (i = 0; i < N; i++) a[i] = (int16_t)((i * 37) % 16001 - 8000);
        mp_gain_init(&g);
        mp_gain_add(&g, 0, q, 1);
        run(&g, a, 0, N);
        for (i = 0; i < N; i++) assert(a[i] > -32768 && a[i] < 32767);
    }

    /* fade: to silence in the asked time, then back */
    mp_gain_init(&g);
    mp_gain_add(&g, 0, MP_GAIN_UNITY, 1);
    for (i = 0; i < N; i++) a[i] = 10000;
    mp_gain_fade(&g, 10000);
    run(&g, a, 0, 24000);
    for (i = 1; i < 24000; i++) assert(a[i] <= a[i - 1] && a[i - 1] - a[i] <= 4);
    assert(a[0] >= 9990 && a[18000] > 800 && a[18000] < 1200 && a[20000] == 0 && a[23999] == 0);
    mp_gain_fade(&g, 0);
    run(&g, a, 24000, N - 24000);
    assert(a[24000] < 100 && a[N - 1] > 7500);
    for (i = 0; i < 20000; i++) b[i] = 10000;
    mp_gain_apply(&g, b, 20000, N);
    assert(b[19999] == 10000);                              /* full volume again after 0.5 s */
    mp_gain_fade(&g, 0);

    /* stop at the end of the track: not at the segment of a resume, exactly at the next track */
    mp_gain_init(&g);
    mp_gain_add(&g, 0, MP_GAIN_UNITY, 1);
    mp_gain_add(&g, 4000, MP_GAIN_UNITY, 0);
    mp_gain_add(&g, 10000, MP_GAIN_UNITY, 1);
    g.stop_after = 1;
    assert(mp_gain_limit(&g, 0, 2048) == 2048);
    mp_gain_apply(&g, a, 2048, 0);
    assert(mp_gain_limit(&g, 2048, 4096) == 4096 && !g.slept);
    mp_gain_apply(&g, a, 4096, 2048);
    assert(mp_gain_limit(&g, 6144, 8192) == 10000 - 6144 && !g.slept);
    mp_gain_apply(&g, a, 10000 - 6144, 6144);
    assert(mp_gain_limit(&g, 10000, 2048) == 0 && g.slept);
    g.stop_after = 0;
    assert(mp_gain_limit(&g, 10000, 2048) == 2048);

    /* full table and wound back ring */
    mp_gain_init(&g);
    for (i = 0; i < MP_GAIN_SEGS - 1; i++) assert(mp_gain_add(&g, (uint32_t)i * 100, MP_GAIN_UNITY, 1));
    assert(!mp_gain_add(&g, 99999, MP_GAIN_UNITY, 1));
    mp_gain_apply(&g, a, 250, 0);
    mp_gain_truncate(&g, 500);
    assert(g.count == 5 && g.cur == 3);
    mp_gain_truncate(&g, 0);
    assert(g.count == 3);                                    /* never behind what is being heard */
}

/* ---- the whole engine ----
 * items: "URL", "rg=<gain>|URL" (value from the server), "orig=<original URL>|URL" (converted stream) */
typedef struct { char **urls; int n; const char *album; } list;

static int resolve(void *ctx, int i, long long start_ms, int attempt, mp_track *t, int *cancel)
{
    list *l = ctx;
    const char *u, *bar;
    (void)start_ms; (void)attempt; (void)cancel;
    if (i < 0 || i >= l->n) return -1;
    u = l->urls[i];
    bar = strchr(u, '|');
    if (bar && !strncmp(u, "rg=", 3)) mp_rg_value(&t->rg, MP_RG_TRACK_GAIN, u + 3, (size_t)(bar - u - 3));
    if (bar && !strncmp(u, "orig=", 5)) snprintf(t->tags_url, sizeof t->tags_url, "%.*s", (int)(bar - u - 5), u + 5);
    t->codec = &mp_codec_flac;
    snprintf(t->url, sizeof t->url, "%s", bar ? bar + 1 : u);
    return 1;
}
static int next_item(void *ctx, int i) { return i + 1 < ((list *)ctx)->n ? i + 1 : -1; }
static int in_album(void *ctx, int i) { const char *a = ((list *)ctx)->album; return i < (int)strlen(a) && a[i] == '1'; }

/* gain play CA out.raw mode preamp untagged albumflags action URL... */
static int play(int argc, char **argv)
{
    list l = { argv + 10, argc - 10, argv[8] };
    mp_net_cfg cfg = { argv[3], 5000 };
    mp_gain_cfg gc = { atoi(argv[5]), atoi(argv[6]), atoi(argv[7]), 0 };
    const char *action = argv[9];
    FILE *f = fopen(argv[4], "wb");
    int16_t pcm[1024 * 2];
    mp_status st;
    long long frames = 0;
    int did = 0, i;
    mp_player *p = mp_player_new(&cfg, resolve, next_item, &l, 1u << 21, 10);
    mp_player_set_gain(p, &gc, in_album);
    if (!strcmp(action, "sleep")) mp_player_stop_after_track(p, 1);
    mp_player_start(p, 0, 0);
    /* wait until everything is decoded: the output is then the same at every run */
    for (i = 0; i < 1000; i++) {
        mp_player_status(p, &st);
        if (!st.buffering) break;
        usleep(10000);
    }
    usleep(600000);
    for (i = 0; i < 4000; i++) {
        mp_player_status(p, &st);
        if (st.finished) break;
        if (mp_player_slept(p) && !did) {
            printf("slept item=%d pos=%lld frames=%lld\n", st.item, st.position_ms, frames);
            mp_player_stop_after_track(p, 0);
            did = 1;
        }
        if (frames == 20 * 1024 && !strcmp(action, "change")) { gc.mode = MP_GAIN_OFF; mp_player_set_gain(p, &gc, in_album); }
        if (frames == 20 * 1024 && !strcmp(action, "fade")) mp_player_fade(p, 500);
        mp_player_render(p, pcm, 1024);
        fwrite(pcm, 4, 1024, f);
        frames += 1024;
    }
    mp_player_status(p, &st);
    printf("finished=%d errors=%u underruns=%u\n", st.finished, st.track_errors, st.underruns);
    mp_player_free(p);
    fclose(f);
    return 0;
}

int gain_main(int argc, char **argv)
{
    if (argc == 3 && !strcmp(argv[2], "unit")) {
        tag_tests();
        mp3_tests();
        flac_head_tests();
        choice_tests();
        apply_tests();
        puts("gain ok");
        return 0;
    }
    if (argc > 10 && !strcmp(argv[2], "play")) return play(argc, argv);
    return 2;
}
