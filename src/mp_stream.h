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
    long long base;         /* offset in the file of the first of them (0 for a prepared head) */
    int requests;           /* made since the opening */
    long long bytes;        /* of bodies received since the opening */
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
/* like mp_stream_open, but only the first `first` bytes are asked, and the connection stays usable: for a track that
 * is opened to seek in it. A server that ignores Range sends everything, as to mp_stream_open. */
int mp_stream_open_start(mp_stream *s, const mp_net_cfg *cfg, const char *url, const char *headers, int *cancel,
                         mp_netinfo *info, size_t first);
/* reads bytes off..off+n-1 (all inside the file) with a request of its own; the stream is not moved. Retried if the
 * network fails. */
enum { MP_FETCH_OK, MP_FETCH_NO /* the server does not do it */, MP_FETCH_FAIL /* network or cancel: s->err */ };
int mp_stream_fetch(mp_stream *s, long long off, void *buf, size_t n);
/* moves to `off`, serving the bytes of `held` (taken over), which begin at `base` <= off, without asking them again */
void mp_stream_hold(mp_stream *s, mp_head *held, long long base, long long off);
/* fills buf as long as it can: less than n only at the end of the track or on error (s->err != 0) */
size_t mp_stream_read(mp_stream *s, void *buf, size_t n);
/* restarts from byte `off` with a Range request; needs the total length. 0 = failed */
int mp_stream_seek(mp_stream *s, long long off);
void mp_stream_close(mp_stream *s);
#endif
