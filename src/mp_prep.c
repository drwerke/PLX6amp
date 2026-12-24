/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_prep.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define PIECE (16 * 1024)

typedef struct {
    mp_prep *owner;
    int cancel;
    size_t limit;
    char url[2048];
    char headers[1536];
} job;

struct mp_prep {
    const mp_net_cfg *cfg;
    mp_prep_keep_fn keep;
    void *ctx;
    pthread_mutex_t mu;
    pthread_cond_t ended;
    int threads;               /* also abandoned ones */
    job *running;              /* the fetch whose result is still wanted */
    mp_head *head;
    char tried[2048];
};

long long mp_prep_audio_start(const unsigned char *d, size_t n)
{
    if (n >= 4 && !memcmp(d, "fLaC", 4)) {
        long long at = 4;
        while (at + 4 <= (long long)n) {
            int last = d[at] & 0x80;
            at += 4 + ((long long)d[at + 1] << 16 | (long long)d[at + 2] << 8 | d[at + 3]);
            if (last) break;
        }
        return at;
    }
    if (n >= 10 && !memcmp(d, "ID3", 3))
        return 10 + ((long long)(d[6] & 127) << 21 | (d[7] & 127) << 14 | (d[8] & 127) << 7 | (d[9] & 127))
               + (d[5] & 0x10 ? 10 : 0);
    return 0;
}

static int wanted(job *j)
{
    mp_prep *p = j->owner;
    if (__atomic_load_n(&j->cancel, __ATOMIC_ACQUIRE)) return 0;
    return !p->keep || p->keep(p->ctx);
}

/* NULL: no Range support, short answer, metadata too large, abandoned... */
static mp_head *fetch(job *j)
{
    char hdr[1600];
    mp_netinfo info;
    mp_http *h;
    mp_head *head = NULL;
    unsigned char *data = NULL;
    long long total, want, keep, got = 0;
    if (!wanted(j)) return NULL;
    snprintf(hdr, sizeof hdr, "%sRange: bytes=0-%lu\r\n", j->headers, (unsigned long)(j->limit - 1));
    h = mp_http_open(j->owner->cfg, "GET", j->url, hdr, NULL, 0, &j->cancel, &info);
    if (!h) return NULL;
    total = mp_http_total(h);
    want = total < (long long)j->limit ? total : (long long)j->limit;
    /* 200 here: Range is ignored, so the rest could not be asked for later */
    if (info.status != 206 || total <= 0 || mp_http_length(h) != want) goto out;
    keep = want < total ? want : total - total / 4;       /* never the whole file */
    data = malloc((size_t)want);
    if (!data) goto out;
    while (got < want) {
        long r;
        if (!wanted(j)) goto out;
        r = mp_http_read(h, data + got, (size_t)(want - got < PIECE ? want - got : PIECE));
        if (r <= 0) goto out;
        got += r;
        /* a cover or tag that would leave too little audio: stop downloading it */
        if (mp_prep_audio_start(data, (size_t)got) > keep - keep / 4) goto out;
    }
    head = calloc(1, sizeof *head);
    if (!head) goto out;
    if (keep < want) {
        unsigned char *smaller = realloc(data, (size_t)keep);
        if (smaller) data = smaller;
    }
    snprintf(head->url, sizeof head->url, "%s", j->url);
    snprintf(head->validator, sizeof head->validator, "%s", mp_http_validator(h));
    head->data = data;
    head->len = (size_t)keep;
    head->length = total;
    data = NULL;
out:
    free(data);
    mp_http_close(h);
    return head;
}

static void *run(void *arg)
{
    job *j = arg;
    mp_prep *p = j->owner;
    mp_head *head = fetch(j);
    pthread_mutex_lock(&p->mu);
    if (p->running == j) {
        p->running = NULL;
        p->head = head;
        head = NULL;
    }
    p->threads--;
    pthread_cond_broadcast(&p->ended);
    pthread_mutex_unlock(&p->mu);
    mp_head_free(head);
    free(j);
    return NULL;
}

mp_prep *mp_prep_new(const mp_net_cfg *cfg, mp_prep_keep_fn keep, void *ctx)
{
    mp_prep *p = calloc(1, sizeof *p);
    if (!p) return NULL;
    p->cfg = cfg; p->keep = keep; p->ctx = ctx;
    pthread_mutex_init(&p->mu, NULL);
    pthread_cond_init(&p->ended, NULL);
    return p;
}

/* mu held: the thread is left to end on its own */
static void abandon(mp_prep *p)
{
    if (p->running) __atomic_store_n(&p->running->cancel, 1, __ATOMIC_RELEASE);
    p->running = NULL;
}

int mp_prep_start(mp_prep *p, const char *url, const char *headers, size_t limit)
{
    pthread_attr_t a;
    pthread_t t;
    job *j;
    int ok = 0;
    if (!limit || strlen(url) >= sizeof j->url || strlen(headers) >= sizeof j->headers) return 0;
    pthread_mutex_lock(&p->mu);
    if (!p->running && strcmp(p->tried, url) && (j = calloc(1, sizeof *j))) {
        j->owner = p;
        j->limit = limit;
        strcpy(j->url, url);
        strcpy(j->headers, headers);
        strcpy(p->tried, url);
        mp_head_free(p->head);
        p->head = NULL;
        pthread_attr_init(&a);
        pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
        pthread_attr_setstacksize(&a, 1 << 20);
        p->running = j;
        p->threads++;
        ok = pthread_create(&t, &a, run, j) == 0;
        pthread_attr_destroy(&a);
        if (!ok) { p->running = NULL; p->threads--; free(j); }
    }
    pthread_mutex_unlock(&p->mu);
    return ok;
}

void mp_prep_target(mp_prep *p, const char *url)
{
    pthread_mutex_lock(&p->mu);
    if (!url || strcmp(p->tried, url)) {
        abandon(p);
        mp_head_free(p->head);
        p->head = NULL;
        p->tried[0] = 0;
    }
    pthread_mutex_unlock(&p->mu);
}

void mp_prep_drop(mp_prep *p, int forget)
{
    pthread_mutex_lock(&p->mu);
    abandon(p);
    mp_head_free(p->head);
    p->head = NULL;
    if (forget) p->tried[0] = 0;
    pthread_mutex_unlock(&p->mu);
}

mp_head *mp_prep_take(void *prep, const char *url)
{
    mp_prep *p = prep;
    mp_head *head = NULL;
    pthread_mutex_lock(&p->mu);
    if (p->running) { abandon(p); p->tried[0] = 0; }
    if (url && p->head && !strcmp(p->head->url, url)) {
        head = p->head;
        p->head = NULL;
        p->tried[0] = 0;       /* used: it may be prepared again */
    }
    pthread_mutex_unlock(&p->mu);
    return head;
}

int mp_prep_busy(mp_prep *p)
{
    int v;
    pthread_mutex_lock(&p->mu);
    v = p->running != NULL;
    pthread_mutex_unlock(&p->mu);
    return v;
}

size_t mp_prep_bytes(mp_prep *p)
{
    size_t v;
    pthread_mutex_lock(&p->mu);
    v = p->running ? p->running->limit : p->head ? p->head->len : 0;
    pthread_mutex_unlock(&p->mu);
    return v;
}

void mp_prep_free(mp_prep *p)
{
    if (!p) return;
    mp_prep_drop(p, 1);
    pthread_mutex_lock(&p->mu);
    while (p->threads) pthread_cond_wait(&p->ended, &p->mu);
    pthread_mutex_unlock(&p->mu);
    pthread_cond_destroy(&p->ended);
    pthread_mutex_destroy(&p->mu);
    free(p);
}
