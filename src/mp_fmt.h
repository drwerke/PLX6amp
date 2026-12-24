/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Format of a converted stream: AAC on request, MP3 whenever the server cannot give it. Plain C, no decoder. */
#ifndef MP_FMT_H
#define MP_FMT_H
#include <stddef.h>

/* what a failed AAC attempt says about the server */
enum { MP_FMT_PASSING, MP_FMT_STRIKE, MP_FMT_REFUSAL };
/* by HTTP status (200 = the stream came but gave no audio): busy servers, proxies and the sign-in say nothing */
int mp_fmt_weight(int status);

/* memory of the refusals, one server at a time (any thread) */
int mp_fmt_refused(const char *server);
void mp_fmt_fail(const char *server, int weight);   /* a refusal at once, two strikes; only after MP3 worked */
void mp_fmt_ok(const char *server);                 /* AAC was heard: strikes forgotten */
void mp_fmt_forget(void);                           /* the setting changed */

/* answer of the decision request */
typedef struct {
    int status;                 /* HTTP code, 0 = none (network, timeout, cancel) */
    int general, transcode;     /* decision codes, >= 2000 = refused */
    char container[12], codec[12];  /* what the server says it will send, "" = it does not say */
} mp_decision;

/* copies a name sent by the server, lower case, letters and digits only (it ends up in the diagnostics) */
void mp_fmt_name(char *out, size_t cap, const char *in);

enum { MP_FMT_UNREADABLE, MP_FMT_MP3, MP_FMT_AAC };
/* decoder for the answer to a request of AAC */
int mp_fmt_decided(const char *container, const char *codec);

/* asks the server: aac = 1 with the AAC profile. 1 = an answer was read, 0 = none (only d->status is meaningful) */
typedef int (*mp_decide_fn)(void *ctx, int aac, mp_decision *d);
/* 1 = open the stream, *aac tells the decoder; -1 = skip the track; -2 = network unavailable.
 * With want_aac a refusal of AAC is followed at once by the MP3 request. */
int mp_fmt_negotiate(const char *server, int want_aac, mp_decide_fn decide, void *ctx, int *aac);

/* 1 = these first bytes can start an ADTS stream (possibly after an ID3 tag) */
int mp_fmt_is_adts(const unsigned char *p, size_t n);
#endif
