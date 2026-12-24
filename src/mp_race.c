/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_race.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

#define TICK_US 10000
#define STUCK_SLACK 500        /* past its timeout an attempt is stuck in the name lookup and frees its slot */

const mp_race_times mp_race_defaults = {
    { 3000, 6000, 10000 }, { 4, 2, 1 }, 400, 2500, 1200, 1500, 700, 3000, 3500, 5000
};

enum { PENDING, RUNNING, DONE };

typedef struct {
    char *url;
    int route, cleartext, after, preferred;
    int state, result, hedged;
    long long start, at;          /* start and answer, from the start of the race */
} cand;

struct mp_race {
    pthread_mutex_t mu;
    mp_race_ops ops;
    mp_race_times t;
    void *ctx;
    int refs;
    int cancel;
    long long t0;
    cand c[MP_RACE_MAX];
    int n;
    int asked, asking;            /* ops.more */
    mp_race_info info;
};

typedef struct { mp_race *r; int i; } job;

static int live_threads, live_races;

static long long now_ms(void)
{
    struct timeval tv;            /* clock_gettime does not exist on iOS 6 */
    gettimeofday(&tv, NULL);
    return (long long)tv.tv_sec * 1000 + tv.tv_usec / 1000;
}

int mp_race_threads(void) { return __atomic_load_n(&live_threads, __ATOMIC_ACQUIRE); }
int mp_race_alive(void) { return __atomic_load_n(&live_races, __ATOMIC_ACQUIRE); }

mp_race *mp_race_new(const mp_race_ops *ops, void *ctx, const mp_race_times *times)
{
    mp_race *r = calloc(1, sizeof *r);
    if (!r) return NULL;
    pthread_mutex_init(&r->mu, NULL);
    r->ops = *ops;
    r->ctx = ctx;
    r->t = times ? *times : mp_race_defaults;
    r->refs = 1;
    __atomic_add_fetch(&live_races, 1, __ATOMIC_ACQ_REL);
    return r;
}

void mp_race_ref(mp_race *r) { __atomic_add_fetch(&r->refs, 1, __ATOMIC_ACQ_REL); }

void mp_race_unref(mp_race *r)
{
    int i;
    if (!r || __atomic_sub_fetch(&r->refs, 1, __ATOMIC_ACQ_REL)) return;
    if (r->ops.release) r->ops.release(r->ctx);
    for (i = 0; i < r->n; i++) free(r->c[i].url);
    pthread_mutex_destroy(&r->mu);
    free(r);
    __atomic_sub_fetch(&live_races, 1, __ATOMIC_ACQ_REL);
}

static int find(const mp_race *r, const char *url)
{
    int i;
    for (i = 0; i < r->n; i++) if (!strcmp(r->c[i].url, url)) return i;
    return -1;
}

int mp_race_add(mp_race *r, const char *url, int route, int cleartext, int after)
{
    int i;
    pthread_mutex_lock(&r->mu);
    i = find(r, url);
    if (i < 0 && r->n < MP_RACE_MAX && route >= 0 && route < MP_ROUTES) {
        cand *c = &r->c[r->n];
        memset(c, 0, sizeof *c);
        c->url = strdup(url);
        if (c->url) {
            c->route = route;
            c->cleartext = !!cleartext;
            c->after = after >= 0 && after < r->n ? after : -1;
            /* the encrypted attempt may be over already */
            if (c->after >= 0 && r->c[c->after].state == DONE && r->c[c->after].result != MP_PROBE_FAILED) {
                c->state = DONE;
                c->result = MP_PROBE_UNREACHABLE;
            }
            i = r->n++;
        }
    }
    pthread_mutex_unlock(&r->mu);
    return i;
}

void mp_race_prefer(mp_race *r, const char *url)
{
    int i;
    pthread_mutex_lock(&r->mu);
    i = find(r, url);
    if (i >= 0) r->c[i].preferred = 1;
    pthread_mutex_unlock(&r->mu);
}

void mp_race_cancel(mp_race *r) { __atomic_store_n(&r->cancel, 1, __ATOMIC_RELEASE); }
int mp_race_cancelled(mp_race *r) { return __atomic_load_n(&r->cancel, __ATOMIC_ACQUIRE); }

void mp_race_info_get(mp_race *r, mp_race_info *out)
{
    pthread_mutex_lock(&r->mu);
    *out = r->info;
    pthread_mutex_unlock(&r->mu);
}

/* the address of an index never changes or moves once added */
const char *mp_race_url(mp_race *r, int i) { return r->c[i].url; }
int mp_race_route(mp_race *r, int i) { return r->c[i].route; }
int mp_race_cleartext(mp_race *r, int i) { return r->c[i].cleartext; }

static void *attempt(void *arg)
{
    job *j = arg;
    mp_race *r = j->r;
    int i = j->i, k, timeout;
    const char *url;
    mp_probe_result res;
    free(j);
    pthread_mutex_lock(&r->mu);
    url = r->c[i].url;
    timeout = r->t.timeout[r->c[i].route];
    pthread_mutex_unlock(&r->mu);
    res = r->ops.probe(r->ctx, url, timeout, &r->cancel);
    pthread_mutex_lock(&r->mu);
    r->c[i].state = DONE;
    r->c[i].result = res;
    r->c[i].at = now_ms() - r->t0;
    if (!mp_race_cancelled(r)) {
        if (res == MP_PROBE_FAILED) r->info.refused++;
        else if (res == MP_PROBE_WRONG) r->info.wrong++;
    }
    if (res != MP_PROBE_FAILED)       /* no cleartext fallback: answered, another server, or nobody there */
        for (k = 0; k < r->n; k++)
            if (r->c[k].after == i && r->c[k].state == PENDING) { r->c[k].state = DONE; r->c[k].result = MP_PROBE_UNREACHABLE; }
    pthread_mutex_unlock(&r->mu);
    mp_race_unref(r);
    __atomic_sub_fetch(&live_threads, 1, __ATOMIC_ACQ_REL);
    return NULL;
}

static void *ask(void *arg)
{
    mp_race *r = arg;
    r->ops.more(r->ctx, r, &r->cancel);
    pthread_mutex_lock(&r->mu);
    r->asking = 0;
    pthread_mutex_unlock(&r->mu);
    mp_race_unref(r);
    __atomic_sub_fetch(&live_threads, 1, __ATOMIC_ACQ_REL);
    return NULL;
}

/* a detached thread holding a reference of its own */
static int spawn(mp_race *r, void *(*fn)(void *), void *arg)
{
    pthread_attr_t a;
    pthread_t th;
    int ok;
    mp_race_ref(r);
    __atomic_add_fetch(&live_threads, 1, __ATOMIC_ACQ_REL);
    pthread_attr_init(&a);
    pthread_attr_setstacksize(&a, 512 * 1024);
    pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
    ok = pthread_create(&th, &a, fn, arg) == 0;
    pthread_attr_destroy(&a);
    if (!ok) {
        __atomic_sub_fetch(&live_threads, 1, __ATOMIC_ACQ_REL);
        __atomic_sub_fetch(&r->refs, 1, __ATOMIC_ACQ_REL);       /* the caller of run still holds one */
    }
    return ok;
}

/* what follows: mutex held */

static int rank(const cand *c) { return c->route * 2 + c->cleartext; }

/* an attempt of a route below `route` is still to come or to answer */
static int live_below(const mp_race *r, int route)
{
    int i;
    for (i = 0; i < r->n; i++) if (r->c[i].state != DONE && r->c[i].route < route) return 1;
    return 0;
}

static int best_answer(const mp_race *r)
{
    int i, b = -1;
    for (i = 0; i < r->n; i++) {
        const cand *c = &r->c[i];
        if (c->state != DONE || c->result != MP_PROBE_OK) continue;
        if (b < 0 || rank(c) < rank(&r->c[b]) || (rank(c) == rank(&r->c[b]) && c->at < r->c[b].at)) b = i;
    }
    return b;
}

static int better_expected(const mp_race *r, int b, long long t)
{
    const cand *w = &r->c[b];
    long long until = r->t.margin;
    int i;
    if (w->route == MP_ROUTE_RELAY)
        until = w->at + r->t.relay_grace > r->t.relay_floor ? w->at + r->t.relay_grace : r->t.relay_floor;
    for (i = 0; i < r->n; i++) {
        if (r->c[i].state == DONE || rank(&r->c[i]) >= rank(w)) continue;
        if (t < (i == w->after ? r->t.sibling_wait : until)) return 1;
    }
    return 0;
}

static int slot_free(const mp_race *r, int route, long long t)
{
    int i, used = 0;
    for (i = 0; i < r->n; i++) {
        const cand *c = &r->c[i];
        if (c->state == RUNNING && c->route == route && !c->hedged && t - c->start < r->t.timeout[route] + STUCK_SLACK) used++;
    }
    return used < r->t.slots[route];
}

static int due(mp_race *r, cand *c, long long t)
{
    if (c->preferred) return 1;
    if (c->route == MP_ROUTE_REMOTE && t < r->t.remote_after && live_below(r, MP_ROUTE_REMOTE)) return 0;
    if (c->route == MP_ROUTE_RELAY && t < r->t.relay_after && live_below(r, MP_ROUTE_RELAY)) return 0;
    if (c->after >= 0) {                 /* a finished encrypted attempt left this one pending only if it FAILED */
        const cand *s = &r->c[c->after];
        if (s->state == DONE) return 1;
        if (s->state != RUNNING || t - s->start < r->t.hedge) return 0;
        c->hedged = 1;
        return 1;
    }
    return 1;
}

/* starts what is due among the routes below `limit`, the preferred addresses first */
static void start_due(mp_race *r, int limit, long long t)
{
    int pass, i;
    for (pass = 0; pass < 2; pass++)
        for (i = 0; i < r->n; i++) {
            cand *c = &r->c[i];
            job *j;
            if (c->state != PENDING || c->preferred != !pass || c->route >= limit || !due(r, c, t)) continue;
            if (!c->hedged && !slot_free(r, c->route, t)) continue;
            j = malloc(sizeof *j);
            if (j) { j->r = r; j->i = i; }
            c->state = RUNNING;
            c->start = t;
            r->info.tried[c->route]++;
            if (!j || !spawn(r, attempt, j)) { free(j); c->state = DONE; c->result = MP_PROBE_FAILED; }
        }
}

int mp_race_run(mp_race *r)
{
    int chosen = -1;
    r->t0 = now_ms();
    while (!mp_race_cancelled(r)) {
        int best, report = -1, better = 0, over;
        mp_race_info info;
        long long t;
        pthread_mutex_lock(&r->mu);
        t = now_ms() - r->t0;
        best = best_answer(r);
        if (best >= 0) {
            if (chosen < 0) {
                if (!better_expected(r, best, t)) report = chosen = best;
            } else if (r->c[best].route < r->c[chosen].route) {
                report = chosen = best;
                better = 1;
            }
        }
        if (best < 0 && !r->asked && r->ops.more && (t >= r->t.more_after || !live_below(r, MP_ROUTES))) {
            r->asked = r->asking = 1;
            if (!spawn(r, ask, r)) r->asking = 0;
        }
        start_due(r, chosen >= 0 ? r->c[chosen].route : best >= 0 ? r->c[best].route + 1 : MP_ROUTES, t);
        if (chosen >= 0) over = !live_below(r, r->c[chosen].route);
        else over = best < 0 && !r->asking && !live_below(r, MP_ROUTES) && (r->asked || !r->ops.more);
        r->info.ms = (int)t;
        info = r->info;
        pthread_mutex_unlock(&r->mu);
        if (report >= 0 && !mp_race_cancelled(r)) r->ops.chosen(r->ctx, report, &info, better);
        if (over) break;
        usleep(TICK_US);
    }
    mp_race_cancel(r);                   /* the attempts still running are not wanted */
    return chosen;
}
