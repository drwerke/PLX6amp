/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Streamed reading of a track: if the connection drops and the server gave the length, resume with Range. */
#ifndef MP_STREAM_H
#define MP_STREAM_H
#include "mp_net.h"

typedef struct {
    const mp_net_cfg *cfg;
    const char *url, *headers;
    int *cancel;
    mp_http *h;
    int fd;                 /* local file ("file:PATH"), -1 = network */
    long long off, length;
    int err, status, retries, resumes;
} mp_stream;

/* url "file:PATH" reads a downloaded file */
int mp_stream_open(mp_stream *s, const mp_net_cfg *cfg, const char *url, const char *headers, int *cancel, mp_netinfo *info);
/* fills buf as long as it can: less than n only at the end of the track or on error (s->err != 0) */
size_t mp_stream_read(mp_stream *s, void *buf, size_t n);
/* restarts from byte `off` with a Range request; needs the total length. 0 = failed */
int mp_stream_seek(mp_stream *s, long long off);
void mp_stream_close(mp_stream *s);
#endif
