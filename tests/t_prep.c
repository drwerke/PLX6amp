/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* The head of the next track: fetching (mp_prep), playing from it (mp_stream) and what the engine measures.
 * prep play CA out.raw LIMIT fetch|plain fast|real URL     prep unit CA BASE URL-of-files */
#include "mp_flac.h"
#include "mp_player.h"
#include "mp_prep.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static char **urls;
static int nurls, keep_ok = 1, resolves;

static int resolve(void *ctx, int i, long long start_ms, int attempt, mp_track *t, int *cancel)
{
    (void)ctx; (void)attempt; (void)cancel;
    if (i < 0 || i >= nurls) return -1;
    t->codec = &mp_codec_flac;
    t->mode = ++resolves;                     /* every opening is told apart */
    if (strstr(urls[i], "/trans/")) {         /* converted stream: resumed by asking again from the second reached */
        t->at_offset = 1;
        t->duration_ms = 20000;
        snprintf(t->url, sizeof t->url, "%s?offset=%lld", urls[i], start_ms / 1000);
    } else snprintf(t->url, sizeof t->url, "%s", urls[i]);
    return 1;
}
static int no_next(void *ctx, int i) { (void)ctx; (void)i; return -1; }
static int in_order(void *ctx, int i) { (void)ctx; return i + 1 < nurls ? i + 1 : -1; }
static int keep(void *ctx) { (void)ctx; return __atomic_load_n(&keep_ok, __ATOMIC_ACQUIRE); }

static void settle(mp_prep *pr)
{
    int i;
    for (i = 0; mp_prep_busy(pr) && i < 4000; i++) usleep(2000);
    assert(!mp_prep_busy(pr));
}

/* renders until the queue is finished or `blocks` blocks have produced sound */
static mp_status drain(mp_player *p, FILE *f, int real, int blocks)
{
    int16_t pcm[1024 * 2];
    mp_status st;
    int i;
    for (i = 0; i < 40000 && blocks; i++) {
        mp_player_status(p, &st);
        if (st.finished) break;
        if (!real && st.buffering && st.buffered_ms < 50) { usleep(1000); continue; }
        mp_player_render(p, pcm, 1024);
        if (f) fwrite(pcm, 4, 1024, f);
        mp_player_status(p, &st);
        if (st.first_ms >= 0) blocks--;
        usleep(real ? 1024 * 1000000 / MP_RATE : 500);
    }
    mp_player_status(p, &st);
    return st;
}

static int audio_start_tests(void)
{
    unsigned char flac[64] = "fLaC", id3[10] = { 'I', 'D', '3', 4, 0, 0, 0, 0, 2, 1 };
    flac[7] = 4;                       /* first block: 4 bytes */
    flac[12] = 0x81; flac[13] = 1;     /* last: 64 KiB of padding */
    assert(mp_prep_audio_start(flac, sizeof flac) == 4 + 8 + 4 + 65536);
    assert(mp_prep_audio_start(flac, 10) == 12);          /* lower bound */
    assert(mp_prep_audio_start(id3, sizeof id3) == 10 + 257);
    assert(mp_prep_audio_start((const unsigned char *)"\xff\xfb\x90\x00 frame!", 10) == 0);
    return 1;
}

int prep_main(int argc, char **argv)
{
    mp_net_cfg cfg = { NULL, 5000 };
    mp_prep *pr;
    mp_player *p;
    mp_status st;

    if (argc >= 9 && !strcmp(argv[2], "play")) {
        size_t limit = (size_t)atol(argv[5]), held = 0;
        int real = !strcmp(argv[7], "real");
        FILE *f = fopen(argv[4], "wb");
        cfg.ca_file = argv[3];
        urls = argv + 8; nurls = 1;
        pr = mp_prep_new(&cfg, keep, NULL);
        p = mp_player_new(&cfg, resolve, no_next, NULL, 1u << 20, 100);
        mp_player_set_heads(p, mp_prep_take, pr);
        if (!strcmp(argv[6], "fetch")) {
            assert(mp_prep_start(pr, urls[0], "X-Test: 1\r\n", limit));
            settle(pr);
            held = mp_prep_bytes(pr);
        }
        mp_player_tap(p);
        mp_player_start(p, 0, 0);
        st = drain(p, f, real, -1);
        printf("held=%zu after=%zu prepared=%d first_ms=%d wait_ms=%d errors=%u resumes=%u underruns=%u total=%u status=%d\n",
               held, mp_prep_bytes(pr), st.prepared, st.first_ms, st.wait_ms, st.track_errors, st.resumes, st.underruns,
               st.underruns_total, st.last_status);
        mp_player_free(p);
        mp_prep_free(pr);
        fclose(f);
        return 0;
    }
    if (argc >= 6 && !strcmp(argv[2], "modes")) {         /* prep modes CA URL... : what is heard, as it is heard */
        int16_t pcm[1024 * 2];
        int item = -1, mode = 0, i;
        cfg.ca_file = argv[3];
        urls = argv + 4; nurls = argc - 4;
        p = mp_player_new(&cfg, resolve, in_order, NULL, 1u << 21, 10);
        mp_player_start(p, 0, 0);
        for (i = 0; i < 3000 && __atomic_load_n(&resolves, __ATOMIC_ACQUIRE) < 3; i++) usleep(2000);
        usleep(100000);                                   /* everything opened, nothing heard */
        mp_player_status(p, &st);
        printf("opened=%d seq=", resolves);
        for (i = 0; i < 40000; i++) {
            mp_player_status(p, &st);
            if (st.item != item || st.mode != mode) printf("%d:%d,", item = st.item, mode = st.mode);
            if (st.finished) break;
            if (st.buffering && st.buffered_ms < 50) { usleep(1000); continue; }
            mp_player_render(p, pcm, 1024);
            usleep(200);
        }
        printf("\n");
        mp_player_free(p);
        return 0;
    }
    if (argc >= 5 && !strcmp(argv[2], "unit")) {
        const char *base = argv[4];
        static char u[6][256];
        static char *list[6];
        char a[256], b[256], stall[256];
        mp_head *h;
        int i, round;
        cfg.ca_file = argv[3];
        assert(audio_start_tests());
        snprintf(a, sizeof a, "%s/p/part/long", base);
        snprintf(b, sizeof b, "%s/p/part/a16", base);
        snprintf(stall, sizeof stall, "%s/p/stall/long", base);
        pr = mp_prep_new(&cfg, keep, NULL);

        /* one at a time, one attempt, the limit */
        assert(mp_prep_start(pr, a, "", 65536));
        settle(pr);
        assert(mp_prep_bytes(pr) == 65536 && !mp_prep_start(pr, a, "", 65536));
        mp_prep_target(pr, a);
        assert(mp_prep_bytes(pr) == 65536);
        assert(!mp_prep_take(pr, b) && mp_prep_bytes(pr) == 65536);
        h = mp_prep_take(pr, a);
        assert(h && h->len == 65536 && h->length > 65536 && h->validator[0] && !mp_prep_bytes(pr));
        mp_head_free(h);
        /* a file smaller than the limit is never held whole */
        assert(mp_prep_start(pr, b, "", 4 << 20));
        settle(pr);
        h = mp_prep_take(pr, b);
        assert(h && (long long)h->len < h->length && (long long)h->len >= h->length / 2);
        mp_head_free(h);
        /* memory warning: freed, not fetched again; forgotten: fetched again */
        assert(mp_prep_start(pr, a, "", 65536));
        settle(pr);
        mp_prep_drop(pr, 0);
        assert(!mp_prep_bytes(pr) && !mp_prep_start(pr, a, "", 65536));
        mp_prep_drop(pr, 1);
        assert(mp_prep_start(pr, a, "", 65536));
        settle(pr);
        /* another target, none at all: dropped */
        mp_prep_target(pr, b);
        assert(!mp_prep_bytes(pr));
        /* a stalled fetch is abandoned at once, by target, drop or playback needing the network */
        for (i = 0; i < 3; i++) {
            assert(mp_prep_start(pr, stall, "", 65536) && mp_prep_busy(pr));
            assert(!mp_prep_start(pr, a, "", 65536));
            usleep(50000);
            if (i == 0) mp_prep_target(pr, a);
            else if (i == 1) mp_prep_drop(pr, 1);
            else assert(!mp_prep_take(pr, NULL));
            assert(!mp_prep_busy(pr) && !mp_prep_bytes(pr));
        }
        /* the buffer running low: abandoned while receiving, nothing kept, no second attempt */
        snprintf(u[0], sizeof u[0], "%s/p/trickle/long", base);
        assert(mp_prep_start(pr, u[0], "", 65536));
        usleep(100000);
        assert(mp_prep_busy(pr));
        __atomic_store_n(&keep_ok, 0, __ATOMIC_RELEASE);
        settle(pr);
        assert(!mp_prep_bytes(pr) && !mp_prep_start(pr, u[0], "", 65536));
        __atomic_store_n(&keep_ok, 1, __ATOMIC_RELEASE);
        /* what gives nothing: closed halfway, Range ignored, a cover larger than the head, 404 */
        for (i = 0; i < 4; i++) {
            const char *bad[] = { "cut/long", "norange/long", "part/art", "part/missing" };
            snprintf(u[0], sizeof u[0], "%s/p/%s", base, bad[i]);
            assert(mp_prep_start(pr, u[0], "", 65536));
            settle(pr);
            assert(!mp_prep_bytes(pr));
        }
        mp_prep_free(pr);

        /* "next" pressed again and again, with the fetch in every state */
        for (i = 0; i < 6; i++) {
            snprintf(u[i], sizeof u[i], "%s/p/part/%s?%d", base, i & 1 ? "a16" : "b16", i);
            list[i] = u[i];
        }
        urls = list; nurls = 6;
        pr = mp_prep_new(&cfg, keep, NULL);
        p = mp_player_new(&cfg, resolve, no_next, NULL, 1u << 18, 10);
        mp_player_set_heads(p, mp_prep_take, pr);
        for (round = 0; round < 40; round++) {
            int item = round % 6;
            if (round % 4 != 3) mp_prep_start(pr, urls[item], "", 32768);
            if (round % 4 == 1) settle(pr);
            if (round % 4 == 2) usleep((useconds_t)(round * 300));
            mp_player_start(p, item, round % 7 == 5 ? 300 : 0);
            if (round % 3) st = drain(p, NULL, 0, 2);
        }
        mp_player_start(p, 0, 0);
        st = drain(p, NULL, 0, -1);
        assert(st.finished && !st.track_errors);
        /* nothing is measured as late until the callback really is; the pause before a restart is not */
        st = drain(p, NULL, 0, 0);
        {
            uint32_t before;
            int16_t pcm[1024 * 2];
            mp_player_clock_reset(p);
            mp_player_render(p, pcm, 1024);
            mp_player_status(p, &st);
            before = st.late_calls;
            mp_player_render(p, pcm, 1024);
            mp_player_status(p, &st);
            assert(st.late_calls == before);
            usleep(150000);
            mp_player_render(p, pcm, 1024);
            mp_player_status(p, &st);
            assert(st.late_calls == before + 1 && st.late_max_ms >= 150);
            usleep(150000);
            mp_player_clock_reset(p);
            mp_player_render(p, pcm, 1024);
            mp_player_start(p, 0, 0);                         /* counted for the session, not for the track */
            mp_player_status(p, &st);
            assert(st.late_calls == before + 1);
        }
        mp_player_free(p);
        mp_prep_free(pr);
        mp_net_flush();
        puts("prep ok");
        return 0;
    }
    return 2;
}
