/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Seeks inside one FLAC as the app does them.  Usage: t_seek URL CA OUT fresh|keep [cancel_after_ms]
 * Positions in ms are read from stdin, one per line ("all" = decode everything from the start); for each, up to
 * FRAMES frames from there are appended to OUT and one line of figures is printed.
 * fresh: a new stream and decoder for every seek, like the app. keep: the same ones. */
#include "mp_flac.h"
#include "mp_net.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

size_t __sanitizer_get_current_allocated_bytes(void) __attribute__((weak));

#ifndef FRAMES
#define FRAMES 6000            /* built a second time with a huge value: everything to the end */
#endif

static long requests;
static long long bytes;

/* linked with --wrap: what really goes through the network */
mp_http *__real_mp_http_open(const mp_net_cfg *, const char *, const char *, const char *, const void *, size_t,
                             int *, mp_netinfo *);
mp_http *__wrap_mp_http_open(const mp_net_cfg *cfg, const char *m, const char *url, const char *h, const void *b,
                             size_t n, int *cancel, mp_netinfo *info)
{
    requests++;
    return __real_mp_http_open(cfg, m, url, h, b, n, cancel, info);
}
long __real_mp_http_read(mp_http *, void *, size_t);
long __wrap_mp_http_read(mp_http *h, void *buf, size_t n)
{
    long r = __real_mp_http_read(h, buf, n);
    if (r > 0) bytes += r;
    return r;
}

static double now(void) { struct timeval t; gettimeofday(&t, NULL); return t.tv_sec * 1e3 + t.tv_usec / 1e3; }

static int cancel, cancel_after;
static void *canceller(void *arg)
{
    usleep((useconds_t)cancel_after * 1000);
    __atomic_store_n(&cancel, 1, __ATOMIC_RELEASE);
    return arg;
}

int main(int argc, char **argv)
{
    mp_net_cfg cfg = { argv[2], 5000 };
    mp_netinfo info;
    mp_stream s;
    void *d = NULL;
    char line[64];
    int16_t pcm[4096 * 2];
    int rate = 0, keep, count = 0;
    size_t base = 0;
    FILE *f;
    if (argc < 5) return 2;
    keep = !strcmp(argv[4], "keep");
    if (argc > 5) cancel_after = atoi(argv[5]);
    f = fopen(argv[3], "wb");
    setvbuf(stdout, NULL, _IOLBF, 0);
    while (fgets(line, sizeof line, stdin)) {
        int all = !strncmp(line, "all", 3), ok = 0, n = 0, left = all ? 1 << 30 : FRAMES, total = 0;
        long long ms = atoll(line);
        long req0 = requests;
        long long bytes0 = bytes;
        double t0 = now(), sought;
        pthread_t th;
        if (cancel_after) { cancel = 0; pthread_create(&th, NULL, canceller, NULL); }
        if (!d) {
            if (!(all || !ms ? mp_stream_open(&s, &cfg, argv[1], NULL, &cancel, &info)
                              : mp_stream_open_start(&s, &cfg, argv[1], NULL, &cancel, &info, 64 * 1024))) {
                printf("ok=0 err=%d req=%ld kb=0 ms=%.0f\n", s.err, requests - req0, now() - t0);
                if (cancel_after) pthread_join(th, NULL);
                continue;
            }
            d = mp_codec_flac.open(&s, &rate);
        }
        ok = d && (all || mp_codec_flac.seek(d, ms));
        sought = now() - t0;
        long req = requests - req0;
        long long got = bytes - bytes0;
        while (ok && left && (n = mp_codec_flac.read(d, pcm, left < 4096 ? left : 4096)) > 0) {
            fwrite(pcm, 4, (size_t)n, f);
            left -= n;
            total += n;
        }
        fflush(f);
        printf("ok=%d err=%d n=%d last=%d req=%ld kb=%lld ms=%.0f\n", ok, s.err, total, n, req, got / 1024, sought);
        if (cancel_after) pthread_join(th, NULL);
        if (!keep || !ok || n < 0) {
            if (d) mp_codec_flac.close(d);
            d = NULL;
            mp_stream_close(&s);
            mp_net_flush();
        }
        if (++count == 10 && __sanitizer_get_current_allocated_bytes) base = __sanitizer_get_current_allocated_bytes();
    }
    if (d) { mp_codec_flac.close(d); mp_stream_close(&s); }
    if (base) printf("heap_growth=%ld\n", (long)(__sanitizer_get_current_allocated_bytes() - base));
    mp_net_flush();
    fclose(f);
    return 0;
}
