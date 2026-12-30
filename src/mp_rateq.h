/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Ratings the server has not received yet: one per track, the last one given (removing a rating is a rating too), each
 * bound to the server it was given for. Kept in a small text file, replaced atomically. No threads, no Objective-C,
 * never trusts the file.
 * Ratings are in tenths of the server's scale: 0 = none, 100 = five stars.
 * A rating changed on the server in the meantime is overwritten: the last one given in the app wins.
 * File: the line "plx6amp-ratings 1", then "SERVER KEY RATING PREVIOUS" lines, oldest first. */
#ifndef MP_RATEQ_H
#define MP_RATEQ_H

#define MP_RATEQ_MAX 500
#define MP_RATEQ_ID 65              /* server and item identifiers: 1..64 letters and digits */

typedef struct {
    char server[MP_RATEQ_ID], key[MP_RATEQ_ID];
    int rating;                     /* to be sent */
    int previous;                   /* last value the server is known to have: shown again if the new one is refused */
} mp_rate;

/* what became of a request */
enum {
    MP_RATE_SENT,                   /* accepted */
    MP_RATE_LATER,                  /* no network, timeout, 5xx...: kept, try again at the next connection event */
    MP_RATE_AUTH,                   /* 401: kept, not to be tried again with the same credentials */
    MP_RATE_REFUSED,                /* any other 4xx: dropped, the server's value is shown again */
    MP_RATE_AGAIN                   /* refused, but a different rating was given meanwhile: that one is kept */
};

typedef struct mp_rateq mp_rateq;

mp_rateq *mp_rateq_new(int max);    /* when full, the oldest rating is dropped */
void mp_rateq_free(mp_rateq *q);
int mp_rateq_count(const mp_rateq *q);

/* adds or replaces the rating of a track; `previous` is taken only when the track was not waiting yet.
 * 0 = invalid identifiers, nothing done */
int mp_rateq_put(mp_rateq *q, const char *server, const char *key, int rating, int previous);
/* the returned pointers are valid until the queue is changed */
const mp_rate *mp_rateq_find(const mp_rateq *q, const char *server, const char *key);
const mp_rate *mp_rateq_next(const mp_rateq *q, const char *server);    /* oldest for this server, NULL = none */
void mp_rateq_set_previous(mp_rateq *q, const char *server, const char *key, int previous);

int mp_rate_outcome(int status);    /* HTTP status, 0 = no answer: MP_RATE_SENT, _LATER, _AUTH or _REFUSED */
/* applies the answer to the request that carried `sent`: returns MP_RATE_*. A rating changed meanwhile stays in the
 * queue. *revert (may be NULL) receives the value to show again, only with MP_RATE_REFUSED */
int mp_rateq_done(mp_rateq *q, const char *server, const char *key, int sent, int status, int *revert);

int mp_rateq_save(const mp_rateq *q, const char *path);     /* 0 = not written, the old file is left as it was */
/* adds what the file holds; lines that make no sense are skipped, as is a file of another kind */
void mp_rateq_load(mp_rateq *q, const char *path);

#endif
