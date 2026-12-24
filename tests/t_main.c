/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Host test program for the C parts. */
#include "mp_flac.h"
#include "mp_fmt.h"
#include "mp_net.h"
#include "mp_player.h"
#include "mp_queue.h"
#include "mp_shuffle.h"
#include "tgl_plural.h"
#include "tgl_ring.h"
#include <assert.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

int gain_main(int argc, char **argv);    /* t_gain.c */
int fx_main(void);                       /* t_fx.c */
int fx_bench(void);
int prep_main(int argc, char **argv);   /* t_prep.c */
int fmt_main(void);                     /* t_fmt.c */

static double now(void) { struct timeval t; gettimeofday(&t, NULL); return t.tv_sec + t.tv_usec / 1e6; }

/* items 0..n-1; "off:URL" = fake transcoding (the address gets ?offset=seconds), "fb:URL" = with fallback,
 * "aac:URL" = conversion with AAC on trial (URL/aac, then URL/mp3; the FLAC decoder stands for both),
 * "orig:URL" = an original that does not open (URL/original) and is then converted like "aac:" */
typedef struct { char **urls; int n; int skip; int resolves; char log[4096]; } queue;
static int resolve(void *ctx, int i, long long start_ms, int attempt, mp_track *t, int *cancel)
{
    queue *q = ctx;
    const char *u;
    (void)cancel;
    if (i < 0 || i >= q->n) return -1;
    u = q->urls[i];
    t->codec = &mp_codec_flac;
    if (!strncmp(u, "off:", 4)) {
        t->at_offset = 1;
        t->duration_ms = 20000;
        snprintf(t->url, sizeof t->url, "%s?offset=%lld", u + 4, start_ms / 1000);
    } else if (!strncmp(u, "aac:", 4) || !strncmp(u, "orig:", 5)) {
        const char *base = strchr(u, ':') + 1;      /* no duration: the short files are not taken for cut streams */
        if (*u == 'o' && !attempt) {
            t->fallback = 1;
            snprintf(t->url, sizeof t->url, "%s/original", base);
        } else {
            int aac = !t->no_trial && !mp_fmt_refused("srv");
            t->at_offset = 1;
            t->mode = aac ? 2 : 1;
            if (aac) { t->fallback = 1; snprintf(t->trial, sizeof t->trial, "srv"); }
            snprintf(t->url, sizeof t->url, "%s/%s?offset=%lld", base, aac ? "aac" : "mp3", start_ms / 1000);
        }
    } else if (!strncmp(u, "fb:", 3)) {
        t->fallback = !attempt;
        snprintf(t->url, sizeof t->url, "%s%s", u + 3, attempt ? "/a16" : "/nope");
    } else snprintf(t->url, sizeof t->url, "%s", u);
    q->resolves++;
    snprintf(q->log + strlen(q->log), sizeof q->log - strlen(q->log), "r%d:%lld:%d,", i, start_ms, attempt);
    return 1;
}
static int next_item(void *ctx, int i)
{
    queue *q = ctx;
    int n = i + 1;
    if (n == __atomic_load_n(&q->skip, __ATOMIC_ACQUIRE)) n++;
    return n < __atomic_load_n(&q->n, __ATOMIC_ACQUIRE) ? n : -1;
}

static void dump(mp_queue *q)
{
    int i;
    for (i = 0; i < mp_queue_count(q); i++) printf("%d ", mp_queue_at(q, i));
}

static int same(mp_queue *q, const int *want, int n)
{
    int i;
    if (mp_queue_count(q) != n) return 0;
    for (i = 0; i < n; i++) if (mp_queue_at(q, i) != want[i]) { dump(q); puts(""); return 0; }
    return 1;
}

static void queue_tests(void)
{
    mp_queue *q = mp_queue_new(7), *q2 = mp_queue_new(9);
    int ids[2000], nat[2000], i, j, seen, k;
    assert(mp_queue_count(q) == 0 && mp_queue_at(q, 0) == -1 && mp_queue_next(q, 1, 0) == -1);
    assert(mp_queue_set(q, 0, 0, ids) == -1);
    assert(mp_queue_set(q, 5, 2, ids) == 3);
    { const int w[] = { 1, 2, 3, 4, 5 }; assert(same(q, w, 5)); }
    assert(mp_queue_next(q, 5, 0) == -1 && mp_queue_next(q, 2, 0) == 3 && mp_queue_prev(q, 1) == -1);
    mp_queue_set_repeat(q, MP_REPEAT_ALL);
    assert(mp_queue_next(q, 5, 0) == 1 && mp_queue_prev(q, 1) == 5);
    mp_queue_set_repeat(q, MP_REPEAT_ONE);
    assert(mp_queue_next(q, 3, 0) == 3 && mp_queue_next(q, 3, 1) == 4 && mp_queue_next(q, 5, 1) == 1);
    mp_queue_set_repeat(q, 99);
    assert(mp_queue_repeat(q) == MP_REPEAT_OFF);
    assert(mp_queue_insert(q, 3, 2, ids));               /* play next */
    { const int w[] = { 1, 2, 3, 6, 7, 4, 5 }; assert(same(q, w, 7)); }
    assert(mp_queue_append(q, 1, ids) && ids[0] == 8);
    mp_queue_move(q, 0, 2);
    { const int w[] = { 2, 3, 1, 6, 7, 4, 5, 8 }; assert(same(q, w, 8)); }
    mp_queue_move(q, 7, 1);
    { const int w[] = { 2, 8, 3, 1, 6, 7, 4, 5 }; assert(same(q, w, 8)); }
    mp_queue_move(q, 1, 9);                              /* out of range: nothing */
    mp_queue_remove(q, 8);
    mp_queue_remove(q, 99);
    { const int w[] = { 2, 3, 1, 6, 7, 4, 5 }; assert(same(q, w, 7)); }
    mp_queue_set_shuffle(q, 1, 6);
    assert(mp_queue_at(q, 0) == 6 && mp_queue_count(q) == 7);
    for (i = 1, seen = 0; i <= 7; i++) seen += mp_queue_pos(q, i) >= 0;
    assert(seen == 7);
    assert(mp_queue_insert(q, 6, 1, ids) && mp_queue_at(q, 1) == ids[0]);
    j = ids[0];
    mp_queue_set_shuffle(q, 0, 6);                       /* the natural order is back, including the added item */
    { const int w[] = { 2, 3, 1, 6, 9, 7, 4, 5 }; assert(j == 9 && same(q, w, 8)); }
    mp_queue_set_shuffle(q, 1, 3);
    assert(mp_queue_set(q, 1000, 500, ids) == ids[500]);  /* shuffle on: the chosen one goes first */
    assert(mp_queue_at(q, 0) == ids[500]);
    for (i = 0, seen = 0; i < 1000; i++) seen += mp_queue_at(q, i) == ids[i];
    assert(seen < 30);
    for (i = 0; i < 1000; i++) assert(mp_queue_pos(q, ids[i]) >= 0);
    /* save and restore */
    for (k = 0; k < 1000; k++) nat[k] = mp_queue_natural(q, k);
    assert(mp_queue_load(q2, 1000, nat, 1, MP_REPEAT_ALL, ids));
    for (k = 0; k < 1000; k++) assert(mp_queue_natural(q2, k) == nat[k]);
    assert(mp_queue_shuffle(q2) && mp_queue_repeat(q2) == MP_REPEAT_ALL);
    mp_queue_set_shuffle(q2, 0, -1);
    for (k = 0; k < 1000; k++) assert(mp_queue_at(q2, k) == ids[nat[k]]);
    nat[0] = nat[1];
    assert(!mp_queue_load(q2, 1000, nat, 0, 0, ids));     /* corrupt data is rejected */
    nat[0] = 5000;
    assert(!mp_queue_load(q2, 1000, nat, 0, 0, ids));
    assert(!mp_queue_load(q2, 100000, NULL, 0, 0, ids));
    assert(mp_queue_load(q2, 3, NULL, 0, 0, ids) && mp_queue_count(q2) == 3);
    mp_queue_remove(q2, ids[0]); mp_queue_remove(q2, ids[1]); mp_queue_remove(q2, ids[2]);
    assert(mp_queue_count(q2) == 0);
    assert(mp_queue_append(q2, 2, ids) && mp_queue_count(q2) == 2);
    mp_queue_free(q); mp_queue_free(q2);
}

static void shuffle_tests(void)
{
    enum { N = 50000 };
    static unsigned char seen[N + 300];
    uint32_t idx[16], n, i, k;
    mp_shuffle s, saved;
    int got, total = 0, cur, ids[16], j, step = 0;
    mp_queue *q;

    /* permutation: bijective for many sizes */
    for (n = 1; n <= 300; n++) {
        static unsigned char hit[300];
        memset(hit, 0, sizeof hit);
        for (k = 0; k < n; k++) { i = mp_shuffle_perm(k, n, 7 * n); assert(i < n && !hit[i]); hit[i] = 1; }
    }
    /* looks random: consecutive indices are rare, seeds give different orders */
    for (j = 0, k = 1; k < 2000; k++) j += mp_shuffle_perm(k, N, 1) == mp_shuffle_perm(k - 1, N, 1) + 1;
    assert(j < 5);
    for (j = 0, k = 0; k < 2000; k++) j += mp_shuffle_perm(k, N, 1) == mp_shuffle_perm(k, N, 2);
    assert(j < 20);

    /* 50,000 tracks as during playback: short queue, refills, network errors and restarts */
    q = mp_queue_new(3);
    mp_shuffle_init(&s, N, 0x1234, 0, 0);
    assert(mp_shuffle_take(&s, idx, 1, 1) == 1);
    cur = mp_queue_set(q, 1, 0, NULL);
    seen[idx[0]] = 1; total = 1;
    mp_shuffle_done(&s, idx[0]);
    while (total < N) {
        int ahead = mp_queue_count(q) - 1 - mp_queue_pos(q, cur), want = mp_shuffle_need(ahead);
        if (want) {
            step++;
            got = mp_shuffle_take(&s, idx, want, 1);
            assert(got > 0);
            if (step % 7 == 0) {                       /* missing block: network down */
                for (j = 0; j < got; j++) mp_shuffle_fail(&s, idx[j]);
            } else if (step % 101 == 0) {              /* app closed with requests in flight */
                saved = s; memset(&s, 0, sizeof s); s = saved; mp_shuffle_recover(&s);
                assert(!s.nfly && s.nretry == got);
            } else {
                for (j = 0; j < got; j++) {
                    assert(idx[j] < N && !seen[idx[j]]);
                    seen[idx[j]] = 1; total++;
                    assert(mp_queue_append(q, 1, ids));
                    mp_shuffle_done(&s, idx[j]);
                }
            }
        }
        if (mp_queue_next(q, cur, 1) >= 0) cur = mp_queue_next(q, cur, 1);
        while (mp_queue_pos(q, cur) > 50) mp_queue_remove(q, mp_queue_at(q, 0));
        assert(mp_queue_count(q) <= 80);
    }
    for (i = 0; i < N; i++) assert(seen[i]);
    /* round finished: a new one, in a different order */
    assert(!s.nfly && !s.nretry);
    assert(mp_shuffle_take(&s, idx, 10, 1) == 10 && idx[0] < N && s.cursor == 10);
    mp_queue_free(q);

    /* the library grows mid-round: the new tracks come later, the old ones are not repeated */
    memset(seen, 0, sizeof seen);
    mp_shuffle_init(&s, 1000, 5, 0, 0);
    for (total = 0; total < 1300; ) {
        got = mp_shuffle_take(&s, idx, 9, 1);
        assert(got > 0);
        for (j = 0; j < got; j++) { assert(!seen[idx[j]]); seen[idx[j]] = 1; mp_shuffle_done(&s, idx[j]); total++; }
        if (total == 504) mp_shuffle_total(&s, 1300);
    }
    /* it shrinks: no index beyond the new total */
    mp_shuffle_init(&s, 1000, 6, 0, 0);
    mp_shuffle_total(&s, 100);
    for (total = 0; (got = mp_shuffle_take(&s, idx, 16, 0)) > 0; total += got)
        for (j = 0; j < got; j++) { assert(idx[j] < 100); mp_shuffle_done(&s, idx[j]); }
    assert(total == 100);
    /* no further round (artist): it just ends; empty library */
    assert(!mp_shuffle_take(&s, idx, 16, 0));
    mp_shuffle_init(&s, 0, 1, 0, 0);
    assert(!mp_shuffle_take(&s, idx, 16, 1));
    /* list in order (Songs): continues from the tapped position */
    mp_shuffle_init(&s, 25, 1, 1, 20);
    assert(mp_shuffle_take(&s, idx, 16, 0) == 5 && idx[0] == 20 && idx[4] == 24);
    for (j = 0; j < 5; j++) mp_shuffle_done(&s, idx[j]);
    assert(mp_shuffle_take(&s, idx, 3, 1) == 3 && idx[0] == 0 && idx[2] == 2);
    /* too many lost requests: never beyond the limit, and none is lost */
    mp_shuffle_init(&s, N, 9, 0, 0);
    for (j = 0; j < 100; j++) got = mp_shuffle_take(&s, idx, 16, 1);
    assert(s.nfly == MP_SH_PENDING && !got);
    mp_shuffle_recover(&s);
    assert(s.nretry == MP_SH_PENDING && s.cursor == MP_SH_PENDING);
    assert(mp_shuffle_need(0) == 12 && mp_shuffle_need(5) == 7 && !mp_shuffle_need(6) && mp_shuffle_need(-1) == 12);
    printf("shuffle ok\n");
}

#define RING_N 400000u
static void *producer(void *a)
{
    tgl_ring *r = a;
    uint32_t i = 0;
    while (i < RING_N) {
        int16_t v[7];
        uint32_t k, n = RING_N - i < 7 ? RING_N - i : 7;
        for (k = 0; k < n; k++) v[k] = (int16_t)(i + k);
        i += tgl_ring_write(r, v, n);
    }
    return NULL;
}

int main(int argc, char **argv)
{
    signal(SIGPIPE, SIG_IGN);
    mp_net_cfg cfg = { NULL, 1500 };
    mp_netinfo info;
    int cancel = 0;

    if (argc >= 3 && !strcmp(argv[1], "gain")) return gain_main(argc, argv);
    if (argc >= 3 && !strcmp(argv[1], "prep")) return prep_main(argc, argv);
    if (argc >= 2 && !strcmp(argv[1], "fx")) return argc > 2 ? fx_bench() : fx_main();
    if (argc >= 2 && !strcmp(argv[1], "fmt")) return fmt_main();
    if (argc >= 2 && !strcmp(argv[1], "unit")) {
        tgl_ring r;
        pthread_t t;
        uint32_t i = 0;
        const char *priv[] = { "10.1.2.3", "172.16.0.1", "172.31.255.1", "192.168.1.1", "127.0.0.1", "169.254.1.1",
                               "::1", "fd00::1", "fe80::1", "::ffff:192.168.0.1" };
        const char *pub[] = { "8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.0.1", "100.64.0.1", "2001:db8::1",
                              "::ffff:8.8.8.8", "non-un-ip" };
        for (i = 0; i < sizeof priv / sizeof *priv; i++) assert(mp_ip_is_private(priv[i]));
        for (i = 0; i < sizeof pub / sizeof *pub; i++) assert(!mp_ip_is_private(pub[i]));
        assert(!tgl_ring_init(&r, 1024));
        pthread_create(&t, NULL, producer, &r);
        for (i = 0; i < RING_N; ) {
            int16_t v[13];
            uint32_t k, n = tgl_ring_read(&r, v, 13);
            for (k = 0; k < n; k++, i++) assert(v[k] == (int16_t)i);
        }
        pthread_join(t, NULL);
        tgl_ring_free(&r);
        queue_tests();
        shuffle_tests();
        assert(tgl_plural_category("en", 1) == TGL_PLURAL_ONE && tgl_plural_category("en", 0) == TGL_PLURAL_OTHER);
        assert(tgl_plural_category("it", 2) == TGL_PLURAL_OTHER && tgl_plural_category("de", 1) == TGL_PLURAL_ONE);
        assert(tgl_plural_category("fr", 0) == TGL_PLURAL_ONE && tgl_plural_category("es", 1) == TGL_PLURAL_ONE);
        puts("unit ok");
        return 0;
    }
    if (argc >= 4 && !strcmp(argv[1], "get")) {          /* get URL CA [file] */
        char buf[3001];
        long n = 0;
        size_t total = 0;
        FILE *f = argc > 4 ? fopen(argv[4], "wb") : NULL;
        cfg.ca_file = argv[3];
        if (argc > 5) cfg.timeout_ms = atoi(argv[5]);
        mp_http *h = mp_http_open(&cfg, "GET", argv[2], "User-Agent: mp-test\r\n", NULL, 0, &cancel, &info);
        if (h) {
            while ((n = mp_http_read(h, buf, sizeof buf)) > 0) { total += (size_t)n; if (f) fwrite(buf, 1, (size_t)n, f); }
            mp_http_close(h);
        }
        if (f) fclose(f);
        printf("err=%d status=%d read=%ld bytes=%zu hs=%d ver=%s cipher=%s detail=%s\n", info.err, info.status, -n, total,
               info.handshake_ms, info.version, info.cipher, info.detail);
        return 0;
    }
    if (argc >= 4 && !strcmp(argv[1], "ka")) {           /* ka CA [flush] URL... : requests in sequence */
        int i;
        cfg.ca_file = argv[2];
        for (i = 3; i < argc; i++) {
            char buf[3001];
            long n = 0;
            size_t total = 0;
            mp_http *h;
            if (!strcmp(argv[i], "flush")) { mp_net_flush(); continue; }
            if (!strcmp(argv[i], "sleep")) { usleep(600000); continue; }
            h = mp_http_open(&cfg, "GET", argv[i], NULL, NULL, 0, &cancel, &info);
            if (h) {
                while ((n = mp_http_read(h, buf, sizeof buf)) > 0) total += (size_t)n;
                mp_http_close(h);
            }
            printf("err=%d,status=%d,read=%ld,bytes=%zu,reused=%d,resumed=%d\n", info.err, info.status, -n, total,
                   info.reused, info.resumed);
        }
        mp_net_flush();
        return 0;
    }
    if (argc >= 6 && !strcmp(argv[1], "seek")) {         /* seek URL CA out.raw ms... : seeks within one FLAC */
        mp_stream s;
        int rate = 0, n = 0, i;
        int16_t pcm[4096 * 2];
        FILE *f = fopen(argv[4], "wb");
        cfg.ca_file = argv[3];
        if (!mp_stream_open(&s, &cfg, argv[2], NULL, &cancel, &info)) { printf("open err=%d\n", s.err); return 0; }
        void *d = mp_codec_flac.open(&s, &rate);
        for (i = 5; d && i < argc; i++) {
            int left = 4096, ok = mp_codec_flac.seek(d, atoll(argv[i]));
            printf("seek%d=%d ", i - 5, ok);
            while (ok && left && (n = mp_codec_flac.read(d, pcm, left)) > 0) { fwrite(pcm, 4, (size_t)n, f); left -= n; }
        }
        if (d) mp_codec_flac.close(d);
        printf("opened=%d err=%d\n", d != NULL, s.err);
        mp_stream_close(&s);
        fclose(f);
        return 0;
    }
    if (argc >= 5 && !strcmp(argv[1], "flac")) {         /* flac URL CA out.raw */
        mp_stream s;
        int rate = 0, n = 0;
        int16_t pcm[4096 * 2];
        FILE *f = fopen(argv[4], "wb");
        cfg.ca_file = argv[3];
        if (!mp_stream_open(&s, &cfg, argv[2], NULL, &cancel, &info)) { printf("open err=%d\n", s.err); return 0; }
        void *d = mp_codec_flac.open(&s, &rate);
        if (d) {
            while ((n = mp_codec_flac.read(d, pcm, 4096)) > 0) fwrite(pcm, 4, (size_t)n, f);
            mp_codec_flac.close(d);
        }
        printf("opened=%d rate=%d last=%d err=%d resumes=%d\n", d != NULL, rate, n, s.err, s.resumes);
        mp_stream_close(&s);
        fclose(f);
        return 0;
    }
    if (argc >= 5 && !strcmp(argv[1], "play")) {         /* play fast|real|cancel CA out.raw URL... */
        const char *mode = argv[2];
        queue q = { argv + 5, argc - 5, -1, 0, "" };
        long long start_ms = 0;
        int append = !strcmp(mode, "append"), resched = !strcmp(mode, "resched") || append, did = 0;
        int real = !strcmp(mode, "real"), last = -1;
        int16_t pcm[1024 * 2];
        mp_status st;
        double t0 = now();
        FILE *f = fopen(argv[4], "wb");
        cfg.ca_file = argv[3];
        cfg.timeout_ms = 5000;
        if (append) q.n--;                    /* the last item is added after decoding is over */
        if (!strncmp(mode, "at=", 3)) start_ms = atoll(mode + 3);
        /* for resched the ring is large: the next track is already in it when the queue changes */
        mp_player *p = mp_player_new(&cfg, resolve, next_item, &q, resched ? 1u << 20 : 1u << 17, real ? 200 : 10);
        mp_player_start(p, 0, start_ms);
        if (!strcmp(mode, "cancel")) {
            usleep(500000);
            double a = now();
            mp_player_stop(p);
            printf("stop_ms=%d\n", (int)((now() - a) * 1000));
        } else for (;;) {
            mp_player_status(p, &st);
            if (st.item != last) { printf("track=%d pos=%lld\n", st.item, st.position_ms); last = st.item; }
            if (resched && !did) {
                usleep(1500000);                             /* everything decoded, nothing consumed yet */
                if (append) __atomic_add_fetch(&q.n, 1, __ATOMIC_RELEASE);  /* the decoding thread has already exited */
                else __atomic_store_n(&q.skip, 1, __ATOMIC_RELEASE);
                mp_player_render(p, pcm, 1024);
                fwrite(pcm, 4, 1024, f);
                mp_player_reschedule(p);
                did = 1;
            }
            if (st.finished) break;
            if (now() - t0 > 60) { puts("timeout"); break; }
            if (!real && st.buffered_ms < 50 && st.buffering) { usleep(1000); continue; }
            mp_player_render(p, pcm, 1024);
            fwrite(pcm, 4, 1024, f);
            usleep(real ? 1024 * 1000000 / MP_RATE : 1000);
        }
        if (strcmp(mode, "cancel")) {
            printf("underruns=%u errors=%u last_err=%d status=%d resumes=%u net=%d item=%d final_ms=%lld log=%s refused=%d mode=%d\n",
                   st.underruns, st.track_errors, st.last_err, st.last_status, st.resumes, st.net_lost, st.item,
                   st.position_ms, q.log, mp_fmt_refused("srv"), st.mode);
            /* second start on the same engine, stopped halfway */
            mp_player_start(p, 0, 0);
            usleep(100000);
        }
        mp_player_free(p);
        fclose(f);
        return 0;
    }
    return 2;
}
