/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_fmt.h"
#include <pthread.h>
#include <stdio.h>
#include <string.h>

static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
static char known[128];         /* the server the two below are about */
static int refused, strikes;

/* mu held */
static void about(const char *server)
{
    if (!strcmp(known, server)) return;
    snprintf(known, sizeof known, "%s", server);
    refused = strikes = 0;
}

int mp_fmt_weight(int status)
{
    if (status == 200 || status == 500 || status == 501) return MP_FMT_STRIKE;
    if (status == 401 || status == 408 || status == 429) return MP_FMT_PASSING;
    return status >= 400 && status < 500 ? MP_FMT_REFUSAL : MP_FMT_PASSING;
}

int mp_fmt_refused(const char *server)
{
    pthread_mutex_lock(&mu);
    int v = !strcmp(known, server) && refused;
    pthread_mutex_unlock(&mu);
    return v;
}

void mp_fmt_fail(const char *server, int weight)
{
    if (weight == MP_FMT_PASSING) return;
    pthread_mutex_lock(&mu);
    about(server);
    if (weight == MP_FMT_REFUSAL || ++strikes >= 2) refused = 1;
    pthread_mutex_unlock(&mu);
}

void mp_fmt_ok(const char *server)
{
    pthread_mutex_lock(&mu);
    about(server);
    strikes = 0;
    pthread_mutex_unlock(&mu);
}

void mp_fmt_forget(void)
{
    pthread_mutex_lock(&mu);
    known[0] = 0;
    refused = strikes = 0;
    pthread_mutex_unlock(&mu);
}

void mp_fmt_name(char *out, size_t cap, const char *in)
{
    size_t n = 0;
    for (; in && *in && n + 1 < cap; in++) {
        char c = *in >= 'A' && *in <= 'Z' ? (char)(*in + 32) : *in;
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) out[n++] = c;
    }
    if (cap) out[n] = 0;
}

int mp_fmt_decided(const char *container, const char *codec)
{
    if (!strcmp(codec, "mp3") || (!*codec && !strcmp(container, "mp3"))) return MP_FMT_MP3;
    if (*codec && strcmp(codec, "aac")) return MP_FMT_UNREADABLE;
    /* AAC (or nothing said: the decoder checks the bytes). These containers are not read as a plain stream. */
    static const char *const no[] = { "mp4", "m4a", "mov", "mkv", "mka", "mpegts", "ts", "webm", "ogg", "flv" };
    for (size_t i = 0; i < sizeof no / sizeof *no; i++)
        if (!strcmp(container, no[i])) return MP_FMT_UNREADABLE;
    return MP_FMT_AAC;
}

int mp_fmt_negotiate(const char *server, int want_aac, mp_decide_fn decide, void *ctx, int *aac)
{
    int ask = want_aac && !mp_fmt_refused(server), failed = MP_FMT_PASSING;
    for (;;) {
        mp_decision d;
        memset(&d, 0, sizeof d);
        int read = decide(ctx, ask, &d), why = MP_FMT_PASSING, format = MP_FMT_MP3;
        if (!read) why = mp_fmt_weight(d.status);
        else if (d.general >= 2000 || d.transcode >= 2000) why = MP_FMT_REFUSAL;
        else if (ask && (format = mp_fmt_decided(d.container, d.codec)) == MP_FMT_UNREADABLE) why = MP_FMT_REFUSAL;
        else {
            /* AAC counts as refused only once MP3 is accepted for the same track: it may be the track */
            mp_fmt_fail(server, failed);
            *aac = ask && format == MP_FMT_AAC;
            return 1;
        }
        if (ask && why != MP_FMT_PASSING) { failed = why; ask = 0; continue; }
        return !read && !d.status ? -2 : -1;
    }
}

int mp_fmt_is_adts(const unsigned char *p, size_t n)
{
    if (n >= 3 && !memcmp(p, "ID3", 3)) return 1;
    /* 12 bits of synchronisation, layer 00 (an MPEG audio layer III frame has 01) */
    return n >= 2 && p[0] == 0xff && (p[1] & 0xf6) == 0xf0;
}
