/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Streamed reading of a track: if the connection drops and the server gave the length, resume with Range. */
#ifndef MP_STREAM_H
#define MP_STREAM_H
#include "mp_net.h"

/* The beginning of a file fetched in advance (see mp_prep.h): compressed bytes, never the whole file. */
typedef struct {
    char url[2048];
    char validator[96];
    long long length;       /* of the whole file */
    size_t len;             /* bytes held, less than length */
    unsigned char *data;
} mp_head;

void mp_head_free(mp_head *head);       /* NULL allowed */

typedef struct {
    const mp_net_cfg *cfg;
    const char *url, *headers;
    int *cancel;
    mp_http *h;
    int fd;                 /* local file ("file:PATH"), -1 = network */
    long long off, length;
    int err, status, retries, resumes;
    int wait_ms;            /* time the server took to answer the first request, -1 = none answered */
    mp_head *head;          /* bytes still to be served from memory; freed once passed */
    int from_head;          /* opened from a head: the server must answer the rest of that same file */
    int pending;            /* the request for what follows the head has not been made yet */
    int stale;              /* it did not: the file changed or cannot be had from there. Open again without the head */
    char validator[96];
} mp_stream;

/* url "file:PATH" reads a downloaded file */
int mp_stream_open(mp_stream *s, const mp_net_cfg *cfg, const char *url, const char *headers, int *cancel, mp_netinfo *info);
/* starts from a head (taken over, freed by the stream): no request until its bytes are used up, then the rest is
 * asked with Range. cfg, url, headers and cancel as above; url must be the one the head was fetched from. */
void mp_stream_open_head(mp_stream *s, const mp_net_cfg *cfg, const char *url, const char *headers, int *cancel,
                         mp_head *head);
/* fills buf as long as it can: less than n only at the end of the track or on error (s->err != 0) */
size_t mp_stream_read(mp_stream *s, void *buf, size_t n);
/* restarts from byte `off` with a Range request; needs the total length. 0 = failed */
int mp_stream_seek(mp_stream *s, long long off);
void mp_stream_close(mp_stream *s);
#endif
