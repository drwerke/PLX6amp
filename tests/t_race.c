/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Choice of the connection. Without arguments: the timing rules, with scripted attempts.
 * "net CA MACHINE ADDRESS,ROUTE,CLEARTEXT,AFTER ...": one race with real requests (tests/race.py).
 * RACE_NO_NET: the scripted part alone, for the ThreadSanitizer build (no OpenSSL built for it). */
#ifndef RACE_NO_NET
#include "mp_probe.h"
#endif
#include "mp_race.h"
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

#define CHECK(c) do { if (!(c)) { printf("FAILED line %d: %s\n", __LINE__, #c); exit(1); } } while (0)

static long long now(void) { struct timeval t; gettimeofday(&t, NULL); return t.tv_sec * 1000LL + t.tv_usec / 1000; }

/* one scripted address. delay past the timeout = silent. stuck = like a name lookup: ignores cancel and timeout */
typedef struct { char url[24]; int route, clear, after, delay, result, stuck; int calls; } addr;
typedef struct {
    addr a[64]; int n;
    addr extra[4]; int n_extra, more_delay, more_calls;
    int running[MP_ROUTES], most[MP_ROUTES];
    /* what the race reported */
    int chosen, chosen_ms, better, better_ms, reports, returned, late_reports;
    mp_race_info info;
    int released;
} script;

static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;

static mp_probe_result fake_probe(void *ctx, const char *url, int timeout, int *cancel)
{
    script *s = ctx;
    addr *a = NULL;
    long long t0 = now();
    int i, d, res;
    pthread_mutex_lock(&mu);
    for (i = 0; i < s->n && !a; i++) if (!strcmp(s->a[i].url, url)) a = &s->a[i];
    for (i = 0; i < s->n_extra && !a; i++) if (!strcmp(s->extra[i].url, url)) a = &s->extra[i];
    a->calls++;
    if (++s->running[a->route] > s->most[a->route] && !a->stuck) s->most[a->route] = s->running[a->route];
    d = a->delay; res = a->result;
    pthread_mutex_unlock(&mu);
    if (!a->stuck && d > timeout) { d = timeout; res = MP_PROBE_UNREACHABLE; }
    while (now() - t0 < d && (a->stuck || !__atomic_load_n(cancel, __ATOMIC_ACQUIRE))) usleep(5000);
    if (!a->stuck && __atomic_load_n(cancel, __ATOMIC_ACQUIRE)) res = MP_PROBE_UNREACHABLE;
    pthread_mutex_lock(&mu);
    s->running[a->route]--;
    pthread_mutex_unlock(&mu);
    return res;
}

static void on_chosen(void *ctx, int i, const mp_race_info *info, int better)
{
    script *s = ctx;
    pthread_mutex_lock(&mu);
    if (s->returned) s->late_reports++;
    if (better) { s->better = i; s->better_ms = info->ms; }
    else { s->chosen = i; s->chosen_ms = info->ms; s->info = *info; }
    s->reports++;
    pthread_mutex_unlock(&mu);
}

static void on_more(void *ctx, mp_race *r, int *cancel)
{
    script *s = ctx;
    long long t0 = now();
    int i;
    s->more_calls++;
    while (now() - t0 < s->more_delay) { if (__atomic_load_n(cancel, __ATOMIC_ACQUIRE)) return; usleep(5000); }
    for (i = 0; i < s->n_extra; i++) mp_race_add(r, s->extra[i].url, s->extra[i].route, s->extra[i].clear, -1);
}

static void on_release(void *ctx) { __atomic_store_n(&((script *)ctx)->released, 1, __ATOMIC_RELEASE); }

static int add(script *s, const char *url, int route, int delay, int result)
{
    addr *a = &s->a[s->n];
    snprintf(a->url, sizeof a->url, "%s", url);
    a->route = route; a->delay = delay; a->result = result; a->after = -1;
    return s->n++;
}

/* an encrypted local address and its cleartext fallback */
static void pair(script *s, int k, int delay, int result, int clear_delay, int clear_result)
{
    char u[24];
    int i, j;
    snprintf(u, sizeof u, "https-%d", k);
    i = add(s, u, MP_ROUTE_LOCAL, delay, result);
    snprintf(u, sizeof u, "http-%d", k);
    j = add(s, u, MP_ROUTE_LOCAL, clear_delay, clear_result);
    s->a[j].clear = 1; s->a[j].after = i;
}

static mp_race *build(script *s, const mp_race_times *t, int more)
{
    mp_race_ops ops = { fake_probe, on_chosen, more ? on_more : NULL, on_release };
    mp_race *r = mp_race_new(&ops, s, t);
    int i;
    s->chosen = s->better = -1;
    for (i = 0; i < s->n; i++) CHECK(mp_race_add(r, s->a[i].url, s->a[i].route, s->a[i].clear, s->a[i].after) == i);
    return r;
}

static void drain(void)
{
    long long t0 = now();
    while ((mp_race_threads() || mp_race_alive()) && now() - t0 < 20000) usleep(5000);
    CHECK(!mp_race_threads() && !mp_race_alive());
}

typedef struct { mp_race *r; int ms; } later;
static void *cancel_later(void *p) { later *l = p; usleep(l->ms * 1000); mp_race_cancel(l->r); mp_race_unref(l->r); return NULL; }
static void cancel_after(mp_race *r, int ms, later *l, pthread_t *th)
{
    l->r = r; l->ms = ms; mp_race_ref(r);
    pthread_create(th, NULL, cancel_later, l);
}

/* runs to the end, or is cancelled after `limit` ms (0 = no limit); returns the duration */
static int run(mp_race *r, script *s, int limit, int *out)
{
    long long t0 = now();
    later l; pthread_t th;
    int res;
    if (limit) cancel_after(r, limit, &l, &th);
    res = mp_race_run(r);
    s->returned = 1;
    if (out) *out = res;
    res = (int)(now() - t0);
    if (limit) pthread_join(th, NULL);
    mp_race_unref(r);
    return res;
}

/* what the old serial search would take, one address after the other with the same timeouts */
static int serial(const script *s)
{
    int i, t = 0;
    for (i = 0; i < s->n; i++) {
        int to = mp_race_defaults.timeout[s->a[i].route], d = s->a[i].delay;
        t += d > to ? to : d;
        if (d <= to && s->a[i].result == MP_PROBE_OK) return t;
    }
    return t;
}

static void show(const char *what, const script *s, int ms)
{
    printf("  %-44s serial %6d ms, now %5d ms%s\n", what, serial(s), ms,
           s->better >= 0 ? " (then a better route)" : "");
}

#define DEAD 999999
#define NEW(s) script *s = calloc(1, sizeof *s)
#define END(s) do { drain(); CHECK(s->released && !s->late_reports); free(s); } while (0)

static void timing(void)
{
    int k, res;
    {   NEW(s);
        for (k = 0; k < 14; k++) pair(s, k, DEAD, MP_PROBE_UNREACHABLE, DEAD, MP_PROBE_UNREACHABLE);
        add(s, "remote", MP_ROUTE_REMOTE, 150, MP_PROBE_OK);
        add(s, "relay", MP_ROUTE_RELAY, 300, MP_PROBE_OK);
        run(build(s, NULL, 0), s, 1600, NULL);
        CHECK(!strcmp(s->a[s->chosen].url, "remote") && s->chosen_ms >= 1150 && s->chosen_ms < 2000);
        CHECK(s->most[MP_ROUTE_LOCAL] == 4 && s->info.tried[MP_ROUTE_RELAY] == 0 && s->reports == 1);
        show("14 silent local + remote", s, s->chosen_ms);
        END(s); }
    {   NEW(s);
        pair(s, 0, 150, MP_PROBE_OK, 10, MP_PROBE_OK);
        add(s, "remote", MP_ROUTE_REMOTE, 50, MP_PROBE_OK);
        run(build(s, NULL, 0), s, 0, &res);
        CHECK(res == 0 && s->chosen == 0 && s->chosen_ms < 600 && s->reports == 1 && !s->a[1].calls);
        show("good local beats remote", s, s->chosen_ms);
        END(s); }
    {   NEW(s);
        pair(s, 0, 1800, MP_PROBE_OK, 10, MP_PROBE_OK);
        add(s, "remote", MP_ROUTE_REMOTE, 200, MP_PROBE_OK);
        run(build(s, NULL, 0), s, 0, &res);
        CHECK(s->chosen == 2 && s->chosen_ms >= 1150 && s->chosen_ms < 1600);
        CHECK(res == 0 && s->better == 0 && s->better_ms >= 1750 && s->reports == 2);
        show("local slower than the margin", s, s->chosen_ms);
        END(s); }
    {   NEW(s);
        for (k = 0; k < 2; k++) pair(s, k, DEAD, MP_PROBE_UNREACHABLE, DEAD, MP_PROBE_UNREACHABLE);
        add(s, "remote", MP_ROUTE_REMOTE, DEAD, MP_PROBE_UNREACHABLE);
        add(s, "relay", MP_ROUTE_RELAY, 150, MP_PROBE_OK);
        run(build(s, NULL, 0), s, 3600, NULL);
        CHECK(!strcmp(s->a[s->chosen].url, "relay") && s->chosen_ms >= 3300 && s->chosen_ms < 3600);
        show("relay only", s, s->chosen_ms);
        END(s); }
    {   NEW(s);                                  /* everything refused at once: the relay does not wait its turn */
        pair(s, 0, 20, MP_PROBE_UNREACHABLE, 20, MP_PROBE_UNREACHABLE);
        add(s, "remote", MP_ROUTE_REMOTE, 30, MP_PROBE_UNREACHABLE);
        add(s, "relay", MP_ROUTE_RELAY, 100, MP_PROBE_OK);
        run(build(s, NULL, 0), s, 0, NULL);
        CHECK(s->chosen == 3 && s->chosen_ms < 600);
        show("others refused, relay", s, s->chosen_ms);
        END(s); }
    {   NEW(s);                                  /* silent everywhere, default times */
        for (k = 0; k < 7; k++) pair(s, k, DEAD, MP_PROBE_UNREACHABLE, DEAD, MP_PROBE_UNREACHABLE);
        add(s, "remote", MP_ROUTE_REMOTE, DEAD, MP_PROBE_UNREACHABLE);
        add(s, "relay", MP_ROUTE_RELAY, DEAD, MP_PROBE_UNREACHABLE);
        k = run(build(s, NULL, 0), s, 0, &res);
        CHECK(res == -1 && !s->reports && k >= 12400 && k < 13500 && s->most[MP_ROUTE_LOCAL] == 4);
        show("all silent", s, k);
        END(s); }
    {   NEW(s);                                  /* no name service: the secure names fail, the number answers */
        pair(s, 0, 40, MP_PROBE_FAILED, 20, MP_PROBE_OK);
        add(s, "remote", MP_ROUTE_REMOTE, 40, MP_PROBE_FAILED);
        add(s, "relay", MP_ROUTE_RELAY, 40, MP_PROBE_FAILED);
        run(build(s, NULL, 0), s, 0, NULL);
        CHECK(s->chosen == 1 && s->chosen_ms < 600);
        show("no DNS / https refused, http good", s, s->chosen_ms);
        END(s); }
    {   NEW(s);                                  /* the name lookup hangs */
        pair(s, 0, 6000, MP_PROBE_FAILED, 20, MP_PROBE_OK);
        s->a[0].stuck = 1;
        k = run(build(s, NULL, 0), s, 0, NULL);
        CHECK(s->chosen == 1 && s->chosen_ms >= 3450 && s->chosen_ms < 4000 && k < 4000 && mp_race_threads() == 1);
        show("name lookup hangs, http by number", s, s->chosen_ms);
        END(s); }
    {   NEW(s);                                  /* another server at the same private address */
        pair(s, 0, 50, MP_PROBE_WRONG, 10, MP_PROBE_OK);
        add(s, "remote", MP_ROUTE_REMOTE, 100, MP_PROBE_OK);
        run(build(s, NULL, 0), s, 0, NULL);
        CHECK(s->chosen == 2 && !s->a[1].calls && s->info.wrong == 1 && s->chosen_ms < 800);
        show("wrong identifier locally", s, s->chosen_ms);
        END(s); }
    {   NEW(s);                                  /* last good was cleartext: the encrypted one still wins */
        pair(s, 0, 300, MP_PROBE_OK, 10, MP_PROBE_OK);
        mp_race *r = build(s, NULL, 0);
        mp_race_prefer(r, "http-0");
        run(r, s, 0, NULL);
        CHECK(s->chosen == 0 && s->reports == 1);
        END(s); }
    {   NEW(s);                                  /* last good local is the 14th address */
        for (k = 0; k < 14; k++) pair(s, k, k == 13 ? 80 : DEAD, k == 13 ? MP_PROBE_OK : MP_PROBE_UNREACHABLE,
                                      DEAD, MP_PROBE_UNREACHABLE);
        add(s, "remote", MP_ROUTE_REMOTE, 70, MP_PROBE_OK);
        mp_race *r = build(s, NULL, 0);
        mp_race_prefer(r, "remote");
        mp_race_prefer(r, "https-13");
        run(r, s, 0, NULL);
        CHECK(s->chosen == 26 && s->chosen_ms < 500);
        show("remembered local, 14th of the list", s, s->chosen_ms);
        END(s); }
    {   NEW(s);                                  /* last good remote, back home */
        pair(s, 0, 500, MP_PROBE_OK, 10, MP_PROBE_OK);
        add(s, "remote", MP_ROUTE_REMOTE, 70, MP_PROBE_OK);
        mp_race *r = build(s, NULL, 0);
        mp_race_prefer(r, "remote");
        run(r, s, 0, NULL);
        CHECK(s->chosen == 0 && s->chosen_ms < 900);
        END(s); }
    {   NEW(s);                                  /* nothing answers: new addresses; the old ones are not tried again */
        add(s, "old", MP_ROUTE_REMOTE, 100, MP_PROBE_UNREACHABLE);
        add(s, "relay", MP_ROUTE_RELAY, 100, MP_PROBE_FAILED);
        strcpy(s->extra[0].url, "old"); strcpy(s->extra[1].url, "new");
        s->extra[0].route = s->extra[1].route = MP_ROUTE_REMOTE;
        s->extra[1].delay = 100; s->extra[1].result = MP_PROBE_OK;
        s->n_extra = 2; s->more_delay = 200;
        k = run(build(s, NULL, 1), s, 0, &res);
        CHECK(res == 2 && s->chosen == 2 && s->a[0].calls == 1 && s->extra[1].calls == 1 && s->more_calls == 1 && k < 1500);
        END(s); }
    {   NEW(s);                                  /* asked in parallel after a while, before the attempts are over */
        add(s, "old", MP_ROUTE_REMOTE, DEAD, MP_PROBE_UNREACHABLE);
        strcpy(s->extra[0].url, "new");
        s->extra[0].route = MP_ROUTE_REMOTE; s->extra[0].delay = 100; s->extra[0].result = MP_PROBE_OK;
        s->n_extra = 1; s->more_delay = 100;
        run(build(s, NULL, 1), s, 0, NULL);
        CHECK(s->chosen == 1 && s->chosen_ms >= 5100 && s->chosen_ms < 5700);
        END(s); }
}

static void changes(void)
{
    int k, res;
    {   NEW(s);                                  /* cancelled halfway, then a new search */
        for (k = 0; k < 8; k++) pair(s, k, DEAD, MP_PROBE_UNREACHABLE, DEAD, MP_PROBE_UNREACHABLE);
        k = run(build(s, NULL, 0), s, 500, &res);
        CHECK(res == -1 && !s->reports && k >= 480 && k < 700);
        drain();
        CHECK(s->released);
        memset(s, 0, sizeof *s);
        add(s, "remote", MP_ROUTE_REMOTE, 50, MP_PROBE_OK);
        run(build(s, NULL, 0), s, 0, &res);
        CHECK(res == 0 && s->reports == 1);
        END(s); }
    {   script *s[20];                           /* changes of network close together: only the last one reports */
        mp_race *r[20];
        pthread_t th[20]; later l[20];
        for (k = 0; k < 20; k++) {
            s[k] = calloc(1, sizeof *s[k]);
            add(s[k], "remote", MP_ROUTE_REMOTE, 200, MP_PROBE_OK);
            r[k] = build(s[k], NULL, 0);
            if (k < 19) { cancel_after(r[k], 20, &l[k], &th[k]); run(r[k], s[k], 0, &res); pthread_join(th[k], NULL);
                          CHECK(res == -1 && !s[k]->reports); }
            else { run(r[k], s[k], 0, &res); CHECK(res == 0 && s[k]->reports == 1); }
        }
        drain();
        for (k = 0; k < 20; k++) { CHECK(s[k]->released && !s[k]->late_reports); free(s[k]); } }
    {   NEW(s);                                  /* late answers: after the choice and after a cancel */
        add(s, "local", MP_ROUTE_LOCAL, 900, MP_PROBE_OK);
        s->a[0].stuck = 1;
        add(s, "remote", MP_ROUTE_REMOTE, 50, MP_PROBE_OK);
        k = run(build(s, NULL, 0), s, 200, &res);
        CHECK(res == -1 && !s->reports && k < 400 && mp_race_threads() == 1 && !__atomic_load_n(&s->released, __ATOMIC_ACQUIRE));
        END(s); }
}

/* many short races with random scripts and short times */
static void many(int rounds)
{
    mp_race_times t = { { 30, 60, 90 }, { 4, 2, 1 }, 4, 25, 12, 15, 7, 30, 35, 50 };
    int n, k, res, chosen = 0;
    srand(1);
    for (n = 0; n < rounds; n++) {
        NEW(s);
        for (k = rand() % 6; k >= 0; k--)
            pair(s, k, rand() % 50, rand() % 4, rand() % 50, rand() % 4);
        add(s, "remote", MP_ROUTE_REMOTE, rand() % 80, rand() % 3);
        add(s, "relay", MP_ROUTE_RELAY, rand() % 100, rand() % 2);
        if (rand() % 3 == 0) s->a[0].stuck = 1;
        run(build(s, &t, n & 1), s, rand() % 4 ? 0 : 1 + rand() % 40, &res);
        CHECK(res == -1 ? !s->reports : s->a[res].result == MP_PROBE_OK);
        chosen += res >= 0;
        END(s);
    }
    printf("  %d races, %d with a route; no thread or race left\n", rounds, chosen);
}

#ifndef RACE_NO_NET
/* real requests */
static const mp_net_cfg *net_cfg;
static const char *net_machine;
static mp_probe_result net_probe(void *ctx, const char *url, int timeout, int *cancel)
{
    (void)ctx;
    return mp_probe_identity(net_cfg, url, "Accept: application/json\r\n", net_machine, timeout, cancel);
}
static void net_chosen(void *ctx, int i, const mp_race_info *info, int better)
{
    mp_race *r = *(mp_race **)ctx;
    printf("%s %d route=%d clear=%d ms=%d refused=%d wrong=%d\n", better ? "better" : "chosen", i, mp_race_route(r, i),
           mp_race_cleartext(r, i), info->ms, info->refused, info->wrong);
}

static int net(int argc, char **argv)
{
    static mp_net_cfg cfg;
    mp_race_ops ops = { net_probe, net_chosen, NULL, NULL };
    mp_race *r;
    int i;
    cfg.ca_file = argv[2];
    net_cfg = &cfg;
    net_machine = strcmp(argv[3], "-") ? argv[3] : NULL;
    r = mp_race_new(&ops, &r, NULL);
    for (i = 4; i < argc; i++) {
        char url[200];
        int route, clear, after;
        CHECK(sscanf(argv[i], "%199[^,],%d,%d,%d", url, &route, &clear, &after) == 4);
        mp_race_add(r, url, route, clear, after);
    }
    printf("result %d\n", mp_race_run(r));
    mp_race_unref(r);
    drain();
    mp_net_flush();
    return 0;
}
#endif

int main(int argc, char **argv)
{
    signal(SIGPIPE, SIG_IGN);
    setvbuf(stdout, NULL, _IOLBF, 0);
#ifndef RACE_NO_NET
    if (argc > 3 && !strcmp(argv[1], "net")) return net(argc, argv);
#endif
    timing();
    changes();
    many(argc > 1 ? atoi(argv[1]) : 150);
    printf("connection choice: OK\n");
    return 0;
}
