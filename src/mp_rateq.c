/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_rateq.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define HEADER "plx6amp-ratings 1\n"
#define LINE 192

struct mp_rateq {
    int n, max;
    mp_rate e[];                        /* oldest first */
};

mp_rateq *mp_rateq_new(int max)
{
    if (max < 1) max = 1;
    mp_rateq *q = calloc(1, sizeof *q + (size_t)max * sizeof q->e[0]);
    if (q) q->max = max;
    return q;
}

void mp_rateq_free(mp_rateq *q) { free(q); }
int mp_rateq_count(const mp_rateq *q) { return q->n; }

static int valid(const char *s)
{
    size_t i = 0;
    if (!s) return 0;
    for (; s[i]; i++)
        if (i >= MP_RATEQ_ID - 1 || !((s[i] >= '0' && s[i] <= '9') || (s[i] >= 'a' && s[i] <= 'z') ||
                                      (s[i] >= 'A' && s[i] <= 'Z'))) return 0;
    return i > 0;
}

static int clamp(int v) { return v < 0 ? 0 : v > 100 ? 100 : v; }

static int find(const mp_rateq *q, const char *server, const char *key)
{
    if (server && key)
        for (int i = 0; i < q->n; i++)
            if (!strcmp(q->e[i].key, key) && !strcmp(q->e[i].server, server)) return i;
    return -1;
}

static void take(mp_rateq *q, int i)
{
    memmove(q->e + i, q->e + i + 1, (size_t)(q->n - i - 1) * sizeof q->e[0]);
    q->n--;
}

int mp_rateq_put(mp_rateq *q, const char *server, const char *key, int rating, int previous)
{
    if (!valid(server) || !valid(key)) return 0;
    mp_rate r;
    memset(&r, 0, sizeof r);
    strcpy(r.server, server);
    strcpy(r.key, key);
    r.rating = clamp(rating);
    r.previous = clamp(previous);
    int i = find(q, server, key);
    if (i >= 0) {                       /* the newest goes to the end: it is the last to be dropped */
        r.previous = q->e[i].previous;
        take(q, i);
    } else if (q->n == q->max) take(q, 0);
    q->e[q->n++] = r;
    return 1;
}

const mp_rate *mp_rateq_find(const mp_rateq *q, const char *server, const char *key)
{
    int i = find(q, server, key);
    return i < 0 ? NULL : &q->e[i];
}

const mp_rate *mp_rateq_next(const mp_rateq *q, const char *server)
{
    for (int i = 0; server && i < q->n; i++)
        if (!strcmp(q->e[i].server, server)) return &q->e[i];
    return NULL;
}

void mp_rateq_set_previous(mp_rateq *q, const char *server, const char *key, int previous)
{
    int i = find(q, server, key);
    if (i >= 0) q->e[i].previous = clamp(previous);
}

int mp_rate_outcome(int status)
{
    if (status >= 200 && status <= 299) return MP_RATE_SENT;
    if (status == 401) return MP_RATE_AUTH;
    if (status >= 400 && status <= 499 && status != 408 && status != 425 && status != 429) return MP_RATE_REFUSED;
    return MP_RATE_LATER;
}

int mp_rateq_done(mp_rateq *q, const char *server, const char *key, int sent, int status, int *revert)
{
    int out = mp_rate_outcome(status), i = find(q, server, key);
    if (i < 0) return out == MP_RATE_REFUSED ? MP_RATE_AGAIN : out;        /* dropped meanwhile */
    int changed = q->e[i].rating != clamp(sent);
    if (out == MP_RATE_SENT) {
        if (changed) q->e[i].previous = clamp(sent);
        else take(q, i);
    } else if (out == MP_RATE_REFUSED) {
        if (changed) return MP_RATE_AGAIN;
        if (revert) *revert = q->e[i].previous;
        take(q, i);
    } else if (out == MP_RATE_LATER && status >= 500) {
        /* a track the server always fails on must not keep the others waiting for ever */
        mp_rate r = q->e[i];
        take(q, i);
        q->e[q->n++] = r;
    }
    return out;
}

/* atomic replacement: temporary file, fsync, rename */
int mp_rateq_save(const mp_rateq *q, const char *path)
{
    char tmp[1024];
    if (snprintf(tmp, sizeof tmp, "%s.tmp", path) >= (int)sizeof tmp) return 0;
    FILE *f = fopen(tmp, "w");
    if (!f) return 0;
    int ok = fputs(HEADER, f) >= 0;
    for (int i = 0; ok && i < q->n; i++)
        ok = fprintf(f, "%s %s %d %d\n", q->e[i].server, q->e[i].key, q->e[i].rating, q->e[i].previous) > 0;
    if (ok) ok = !fflush(f) && !fsync(fileno(f));
    if (fclose(f)) ok = 0;
    if (ok) ok = !rename(tmp, path);
    if (!ok) unlink(tmp);
    return ok;
}

void mp_rateq_load(mp_rateq *q, const char *path)
{
    FILE *f = fopen(path, "r");
    if (!f) return;
    char line[LINE];
    if (fgets(line, sizeof line, f) && !strcmp(line, HEADER)) {
        int whole = 1;                  /* the line before ended here */
        while (fgets(line, sizeof line, f)) {
            int was = whole;
            whole = strchr(line, '\n') != NULL;
            if (!was || !whole) continue;       /* too long, cut short or holding a zero byte */
            char server[MP_RATEQ_ID], key[MP_RATEQ_ID], end = 0;
            int rating, previous;
            if (sscanf(line, "%64s %64s %3d %3d%c", server, key, &rating, &previous, &end) != 5 || end != '\n' ||
                rating < 0 || rating > 100 || previous < 0 || previous > 100) continue;
            mp_rateq_put(q, server, key, rating, previous);
        }
    }
    fclose(f);
}
