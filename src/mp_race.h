/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Choice of the connection to the server: the candidate addresses are tried in parallel, local ones first, then the
 * remote ones, then the relay. The attempt itself is a function given by the caller, so that the timing rules can be
 * tested without a network.
 *
 * Every attempt runs in a detached thread that holds a reference to the race: mp_race_run returns as soon as the
 * choice is made, also while a name lookup (which cannot be interrupted) is still waiting. The race, and with it the
 * caller's context, is freed when the last user lets go. */
#ifndef MP_RACE_H
#define MP_RACE_H

enum { MP_ROUTE_LOCAL, MP_ROUTE_REMOTE, MP_ROUTE_RELAY, MP_ROUTES };

/* FAILED: no usable answer (the cleartext sibling is worth a try); UNREACHABLE: not even a TCP connection (it is not);
 * WRONG: another device or server answered */
typedef enum { MP_PROBE_OK, MP_PROBE_FAILED, MP_PROBE_UNREACHABLE, MP_PROBE_WRONG } mp_probe_result;

#define MP_RACE_MAX 64

typedef struct {
    int ms;                        /* from the start of mp_race_run to this choice */
    int tried[MP_ROUTES];          /* attempts started */
    int refused;                   /* answered or connected, but no usable answer */
    int wrong;                     /* another server */
} mp_race_info;

typedef struct mp_race mp_race;

typedef struct {
    /* attempt thread. *cancel becomes 1 when the answer is no longer wanted */
    mp_probe_result (*probe)(void *ctx, const char *url, int timeout_ms, int *cancel);
    /* thread of mp_race_run. better = 0: the choice; 1: a better route answered after it */
    void (*chosen)(void *ctx, int index, const mp_race_info *info, int better);
    /* may be NULL. Own thread, once, when nothing has answered after a while: asks for further addresses and adds them
     * with mp_race_add */
    void (*more)(void *ctx, mp_race *r, int *cancel);
    /* may be NULL. The context is no longer used by any thread */
    void (*release)(void *ctx);
} mp_race_ops;

typedef struct {                   /* all in milliseconds, from the start of the race */
    int timeout[MP_ROUTES];        /* of one attempt */
    int slots[MP_ROUTES];          /* attempts at the same time */
    int remote_after, relay_after; /* head start of the better routes */
    int margin;                    /* a remote answer waits for a local one until then */
    int relay_floor, relay_grace;  /* a relay answer waits until then, and at least this long */
    int sibling_wait;              /* a cleartext answer waits for the encrypted one of the same address */
    int hedge;                     /* encrypted attempt still pending after this long: cleartext is tried as well */
    int more_after;                /* further addresses are asked for if nothing answered by then */
} mp_race_times;

extern const mp_race_times mp_race_defaults;

/* NULL times = mp_race_defaults. The caller holds one reference. */
mp_race *mp_race_new(const mp_race_ops *ops, void *ctx, const mp_race_times *times);
/* `after`: index of the encrypted attempt on the same address, of which this cleartext one is the fallback; -1 = none.
 * Returns the index; an address already present is not added again. -1 = no room. Any thread. */
int mp_race_add(mp_race *r, const char *url, int route, int cleartext, int after);
/* this address worked last time: tried at once, whatever its route. Before mp_race_run. */
void mp_race_prefer(mp_race *r, const char *url);
/* Blocks until the choice is made and no better route can still answer, or until cancelled. Returns the index of the
 * last choice, -1 = none. Once only. */
int mp_race_run(mp_race *r);
void mp_race_cancel(mp_race *r);
int mp_race_cancelled(mp_race *r);
void mp_race_info_get(mp_race *r, mp_race_info *out);
const char *mp_race_url(mp_race *r, int index);
int mp_race_route(mp_race *r, int index);
int mp_race_cleartext(mp_race *r, int index);
void mp_race_ref(mp_race *r);
void mp_race_unref(mp_race *r);
/* threads and races still in existence, for the tests */
int mp_race_threads(void);
int mp_race_alive(void);
#endif
