/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_stream.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int mp_stream_open(mp_stream *s, const mp_net_cfg *cfg, const char *url, const char *headers, int *cancel, mp_netinfo *info)
{
    memset(s, 0, sizeof *s);
    s->cfg = cfg; s->url = url; s->headers = headers; s->cancel = cancel;
    s->fd = -1;
    if (!strncmp(url, "file:", 5)) {
        struct stat st;
        memset(info, 0, sizeof *info);
        s->fd = open(url + 5, O_RDONLY);
        if (s->fd < 0 || fstat(s->fd, &st)) { mp_stream_close(s); s->err = info->err = MP_E_PROTO; return 0; }
        s->length = (long long)st.st_size;
        return 1;
    }
    s->h = mp_http_open(cfg, "GET", url, headers, NULL, 0, cancel, info);
    s->status = info->status;
    if (!s->h) { s->err = info->err; return 0; }
    if (info->status != 200) { s->err = MP_E_PROTO; mp_stream_close(s); return 0; }
    s->length = mp_http_length(s->h);
    return 1;
}

static int reopen(mp_stream *s)
{
    char hdr[2048];
    mp_netinfo info;
    mp_http_close(s->h);
    snprintf(hdr, sizeof hdr, "%sRange: bytes=%lld-\r\n", s->headers ? s->headers : "", s->off);
    s->h = mp_http_open(s->cfg, "GET", s->url, hdr, NULL, 0, s->cancel, &info);
    if (!s->h) { s->err = info.err; return 1; }       /* retry at the next round */
    if (info.status != 206 || mp_http_length(s->h) != s->length - s->off) {
        s->status = info.status;
        mp_http_close(s->h); s->h = NULL; s->err = MP_E_PROTO;
        return 0;
    }
    s->err = 0;
    return 1;
}

static int resume(mp_stream *s)
{
    if (s->length <= 0 || s->retries >= 3 || s->err == MP_E_CANCEL) return 0;
    s->retries++;
    usleep(500000);
    if (!reopen(s)) return 0;
    if (s->h) s->resumes++;
    return 1;
}

int mp_stream_seek(mp_stream *s, long long off)
{
    if (s->length <= 0 || off < 0 || off >= s->length) return 0;
    if (s->fd >= 0) {
        if (lseek(s->fd, (off_t)off, SEEK_SET) < 0) return 0;
        s->off = off; s->err = 0;
        return 1;
    }
    s->off = off;
    s->retries = 0;
    s->err = 0;
    if (!reopen(s)) return 0;
    return s->h != NULL;
}

size_t mp_stream_read(mp_stream *s, void *buf, size_t n)
{
    size_t got = 0;
    while (s->fd >= 0 && got < n) {
        ssize_t r = read(s->fd, (char *)buf + got, n - got);
        if (r > 0) { got += (size_t)r; s->off += r; continue; }
        if (r < 0 && errno == EINTR) continue;
        if (r < 0) s->err = MP_E_PROTO;          /* not a network error: nothing to reconnect */
        return got;
    }
    if (s->fd >= 0) return got;
    while (got < n) {
        long r;
        if (!s->h) { if (s->err && resume(s)) continue; break; }
        r = mp_http_read(s->h, (char *)buf + got, n - got);
        if (r > 0) { got += (size_t)r; s->off += r; s->retries = 0; continue; }
        if (r == 0) break;
        s->err = (int)-r;
        if (!resume(s)) break;
    }
    return got;
}

void mp_stream_close(mp_stream *s)
{
    mp_http_close(s->h); s->h = NULL;
    if (s->fd >= 0) close(s->fd);
    s->fd = -1;
}
