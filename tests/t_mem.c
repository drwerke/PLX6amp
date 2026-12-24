/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Heap held at steady state by the engine used as the app uses it: hundreds of track changes over TLS, skips, seeks,
 * reschedules, a refilled shuffle queue, and one short-lived thread per small request.  Usage: t_mem URL CA */
#include "mp_flac.h"
#include "mp_net.h"
#include "mp_player.h"
#include "mp_prep.h"
#include "mp_queue.h"
#include "mp_shuffle.h"
#include <pthread.h>
#include <stddef.h>
size_t __sanitizer_get_current_allocated_bytes(void);   /* from the ASan runtime */
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define ROUNDS 8
#define TRACKS 50               /* per round */
#define HISTORY 50

static const char *URL;
static mp_net_cfg net;
static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
static mp_queue *q;

static void *request(void *arg)          /* like the timeline or a shuffle refill: its own thread */
{
    char url[512], buf[4096];
    mp_netinfo info;
    mp_http *h;
    snprintf(url, sizeof url, "%s/small", URL);
    h = mp_http_open(&net, arg ? "POST" : "GET", url, "X-Test: 1\r\n", NULL, 0, NULL, &info);
    if (h) while (mp_http_read(h, buf, sizeof buf) > 0) { }
    else { printf("FAIL  request: %s\n", mp_err_text(info.err)); exit(1); }
    mp_http_close(h);
    return NULL;
}

/* the head of a track, as fetched before "next" */
static void prepare(mp_prep *pr, int item, int wait)
{
    char url[512];
    int i;
    snprintf(url, sizeof url, "%s/flac/%d", URL, item % 3);
    mp_prep_drop(pr, 1);
    mp_prep_start(pr, url, "X-Test: 1\r\n", 32768);
    for (i = 0; wait && mp_prep_busy(pr) && i < 4000; i++) usleep(1000);
}

static void side(int post)
{
    pthread_t t;
    pthread_create(&t, NULL, request, post ? "" : NULL);
    pthread_join(t, NULL);
}

static int resolve(void *ctx, int item, long long start_ms, int attempt, mp_track *t, int *cancel)
{
    (void)ctx; (void)start_ms; (void)attempt; (void)cancel;
    snprintf(t->url, sizeof t->url, "%s/flac/%d", URL, item % 3);
    snprintf(t->headers, sizeof t->headers, "X-Test: 1\r\n");
    t->codec = &mp_codec_flac;
    return 1;
}

static int next_item(void *ctx, int item)
{
    int n;
    (void)ctx;
    pthread_mutex_lock(&mu);
    n = mp_queue_next(q, item, 0);
    pthread_mutex_unlock(&mu);
    return n;
}

/* append as the app does, forgetting what is far behind */
static void refill(int current)
{
    int ids[4];
    pthread_mutex_lock(&mu);
    if (mp_queue_count(q) - 1 - mp_queue_pos(q, current) < 6) mp_queue_append(q, 4, ids);
    while (mp_queue_pos(q, current) > HISTORY) mp_queue_remove(q, mp_queue_at(q, 0));
    pthread_mutex_unlock(&mu);
}

int main(int argc, char **argv)
{
    mp_player *p;
    mp_status st;
    int16_t pcm[1024 * 2];
    long long cpu = 0, audio = 0;
    size_t heap[ROUNDS];
    int round, ids[8], item, changes = 0, errors = 0;
    if (argc < 3) return 2;
    signal(SIGPIPE, SIG_IGN);
    setvbuf(stdout, NULL, _IOLBF, 0);
    URL = argv[1];
    net.ca_file = argv[2];
    net.timeout_ms = 5000;
    q = mp_queue_new(1);
    mp_queue_set(q, 8, 0, ids);
    item = ids[0];
    p = mp_player_new(&net, resolve, next_item, NULL, 1u << 17, 10);
    mp_prep *pr = mp_prep_new(&net, NULL, NULL);
    int heads = 0;
    mp_player_set_heads(p, mp_prep_take, pr);
    mp_player_start(p, item, 0);
    for (round = 0; round < ROUNDS; round++) {
        int in_round = 0, turns = 0;
        while (in_round < TRACKS && ++turns < 2000000) {
            mp_player_status(p, &st);
            if (st.item >= 0 && st.item != item) {
                item = st.item;
                in_round++; changes++;
                refill(item);
                side(0);
                side(1);
                if (in_round % 10 == 3) {                                       /* skip */
                    int n = next_item(NULL, item);
                    cpu += st.cpu_us; audio += st.audio_us; errors += (int)st.track_errors;
                    prepare(pr, n, 1);
                    mp_player_start(p, n, 0);
                } else if (in_round % 10 == 4) {                                /* head dropped, or still coming */
                    prepare(pr, next_item(NULL, item), in_round % 20 == 4);
                    if (in_round % 20 == 4) mp_prep_target(pr, NULL);
                } else if (in_round % 10 == 6) {                                /* seek */
                    cpu += st.cpu_us; audio += st.audio_us; errors += (int)st.track_errors;
                    mp_player_start(p, item, 500);
                } else if (in_round % 10 == 9) {                                /* queue changed */
                    int one;
                    pthread_mutex_lock(&mu);
                    mp_queue_insert(q, item, 1, &one);
                    pthread_mutex_unlock(&mu);
                    mp_player_reschedule(p);
                }
                continue;
            }
            if (st.finished) { printf("FAIL  queue ran out\n"); return 1; }
            if (st.buffering && st.buffered_ms < 50) { usleep(500); continue; }
            mp_player_render(p, pcm, 1024);
            {
                mp_status now;
                mp_player_status(p, &now);
                if (in_round % 10 == 4 && now.prepared) heads++;      /* started by the skip at 3 */
            }
            usleep(200);
        }
        if (in_round < TRACKS) { printf("FAIL  stuck at track %d\n", changes); return 1; }
        /* quiescent point: nothing playing, but connections, sessions and tables stay as in the app */
        mp_player_status(p, &st);
        cpu += st.cpu_us; audio += st.audio_us; errors += (int)st.track_errors;
        mp_player_stop(p);
        mp_prep_drop(pr, 1);
        usleep(100000);                                                         /* abandoned fetches end */
        heap[round] = __sanitizer_get_current_allocated_bytes();
        printf("round %d: %d track changes, heap %zu bytes, decoder CPU so far %.2f%%\n", round, changes, heap[round],
               audio ? 100.0 * cpu / audio : 0);
        mp_player_start(p, item, 0);
    }
    mp_player_free(p);
    mp_prep_free(pr);
    mp_queue_free(q);
    mp_net_flush();
    {
        long grown = (long)heap[ROUNDS - 1] - (long)heap[1];
        int ok = grown < 65536 && !errors && heads;
        printf("%s heap at steady state: %ld bytes more after %d further track changes, %d track errors\n",
               ok ? "ok   " : "FAIL ", grown, (ROUNDS - 2) * TRACKS, errors);
        return !ok;
    }
}
