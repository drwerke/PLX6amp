/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_stream.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

void mp_head_free(mp_head *head)
{
    if (!head) return;
    free(head->data);
    free(head);
}

static long long now_ms(void)
{
    struct timeval t;
    gettimeofday(&t, NULL);
    return (long long)t.tv_sec * 1000 + t.tv_usec / 1000;
}

/* a request, timing the first answer */
static mp_http *request(mp_stream *s, const char *headers, mp_netinfo *info)
{
    long long t0 = now_ms();
    mp_http *h = mp_http_open(s->cfg, "GET", s->url, headers, NULL, 0, s->cancel, info);
    s->requests++;
    if (h && s->wait_ms < 0) s->wait_ms = (int)(now_ms() - t0);
    return h;
}

void mp_stream_open_head(mp_stream *s, const mp_net_cfg *cfg, const char *url, const char *headers, int *cancel,
                         mp_head *head)
{
    memset(s, 0, sizeof *s);
    s->cfg = cfg; s->url = url; s->headers = headers; s->cancel = cancel;
    s->fd = -1; s->wait_ms = -1;
    s->head = head; s->from_head = s->pending = 1;
    s->length = head->length;
    memcpy(s->validator, head->validator, sizeof s->validator);
}

int mp_stream_open(mp_stream *s, const mp_net_cfg *cfg, const char *url, const char *headers, int *cancel, mp_netinfo *info)
{
    memset(s, 0, sizeof *s);
    s->cfg = cfg; s->url = url; s->headers = headers; s->cancel = cancel;
    s->fd = -1; s->wait_ms = -1;
    if (!strncmp(url, "file:", 5)) {
        struct stat st;
        memset(info, 0, sizeof *info);
        s->fd = open(url + 5, O_RDONLY);
        if (s->fd < 0 || fstat(s->fd, &st)) { mp_stream_close(s); s->err = info->err = MP_E_PROTO; return 0; }
        s->length = (long long)st.st_size;
        return 1;
    }
    s->h = request(s, headers, info);
    s->status = info->status;
    if (!s->h) { s->err = info->err; return 0; }
    if (info->status != 200) { s->err = MP_E_PROTO; mp_stream_close(s); return 0; }
    s->length = mp_http_length(s->h);
    snprintf(s->validator, sizeof s->validator, "%s", mp_http_validator(s->h));
    return 1;
}

/* n bytes of a response body; 0 = not all of them */
static int body_read(mp_stream *s, mp_http *h, void *buf, size_t n)
{
    size_t got = 0;
    while (got < n) {
        long r = mp_http_read(h, (char *)buf + got, n - got);
        if (r <= 0) { s->err = r ? (int)-r : MP_E_TRUNCATED; return 0; }
        got += (size_t)r;
        s->bytes += r;
    }
    return 1;
}

int mp_stream_open_start(mp_stream *s, const mp_net_cfg *cfg, const char *url, const char *headers, int *cancel,
                         mp_netinfo *info, size_t first)
{
    char hdr[2048];
    mp_head *head = NULL;
    long long total, want;
    if (!strncmp(url, "file:", 5)) return mp_stream_open(s, cfg, url, headers, cancel, info);
    memset(s, 0, sizeof *s);
    s->cfg = cfg; s->url = url; s->headers = headers; s->cancel = cancel;
    s->fd = -1; s->wait_ms = -1;
    snprintf(hdr, sizeof hdr, "%sRange: bytes=0-%lu\r\n", headers ? headers : "", (unsigned long)(first - 1));
    s->h = request(s, hdr, info);
    s->status = info->status;
    if (!s->h) { s->err = info->err; return 0; }
    snprintf(s->validator, sizeof s->validator, "%s", mp_http_validator(s->h));
    if (info->status == 200) { s->length = mp_http_length(s->h); return 1; }      /* Range ignored: the whole file */
    total = mp_http_total(s->h);
    want = total < (long long)first ? total : (long long)first;
    if (info->status == 206 && total > 0 && mp_http_length(s->h) == want && (head = calloc(1, sizeof *head)) != NULL &&
        (head->data = malloc((size_t)want)) != NULL && body_read(s, s->h, head->data, (size_t)want)) {
        head->len = (size_t)want;
        head->length = s->length = total;
        mp_http_close(s->h); s->h = NULL;
        s->head = head;
        s->pending = 1;
        s->err = 0;
        return 1;
    }
    /* anything else: the ordinary opening, which also reports the errors as always */
    mp_head_free(head);
    mp_http_close(s->h); s->h = NULL;
    return mp_stream_open(s, cfg, url, headers, cancel, info);
}

static int cancelled(const mp_stream *s) { return s->cancel && __atomic_load_n(s->cancel, __ATOMIC_ACQUIRE); }

int mp_stream_fetch(mp_stream *s, long long off, void *buf, size_t n)
{
    char hdr[2048];
    int attempt, i, err;
    snprintf(hdr, sizeof hdr, "%sRange: bytes=%lld-%lld\r\n", s->headers ? s->headers : "", off, off + (long long)n - 1);
    for (attempt = 0;; attempt++) {
        mp_netinfo info;
        mp_http *h = request(s, hdr, &info);
        err = info.err;
        if (h) {
            if (info.status != 206 || mp_http_length(h) != (long long)n || mp_http_total(h) != s->length ||
                (s->validator[0] && strcmp(s->validator, mp_http_validator(h)))) {
                mp_http_close(h);
                return MP_FETCH_NO;
            }
            if (body_read(s, h, buf, n)) { mp_http_close(h); s->err = 0; return MP_FETCH_OK; }
            mp_http_close(h);
            err = s->err;
            s->err = 0;
        }
        if (cancelled(s)) err = MP_E_CANCEL;
        if (err == MP_E_CANCEL || (mp_err_is_network(err) && attempt >= 3)) { s->err = err; return MP_FETCH_FAIL; }
        if (!mp_err_is_network(err)) return MP_FETCH_NO;
        for (i = 0; i < 10 && !cancelled(s); i++) usleep(50000);
        s->resumes++;
    }
}

void mp_stream_hold(mp_stream *s, mp_head *held, long long base, long long off)
{
    mp_http_close(s->h); s->h = NULL;
    mp_head_free(s->head);
    s->head = held;
    s->base = base;
    s->off = off;
    s->pending = 1;
    s->err = 0;
    s->retries = 0;
}

/* Range ignored for the rest of a head, but the same file is sent whole: pass over what is already had */
static int skip_had(mp_stream *s)
{
    char tmp[4096];
    long long left = s->off;
    while (left) {
        long r = mp_http_read(s->h, tmp, (size_t)(left < (long long)sizeof tmp ? left : (long long)sizeof tmp));
        if (r <= 0) {                                    /* retry at the next round */
            mp_http_close(s->h); s->h = NULL;
            s->err = r ? (int)-r : MP_E_TRUNCATED;
            return 1;
        }
        left -= r;
    }
    s->err = 0;
    return 1;
}

static int reopen(mp_stream *s)
{
    char hdr[2048];
    mp_netinfo info;
    mp_http_close(s->h);
    snprintf(hdr, sizeof hdr, "%sRange: bytes=%lld-\r\n", s->headers ? s->headers : "", s->off);
    s->h = request(s, hdr, &info);
    if (!s->h) { s->err = info.err; return 1; }       /* retry at the next round */
    int other = s->from_head && s->validator[0] && strcmp(s->validator, mp_http_validator(s->h));
    if (s->from_head && !other && info.status == 200 && mp_http_length(s->h) == s->length) return skip_had(s);
    if (info.status != 206 || mp_http_length(s->h) != s->length - s->off || other) {
        s->status = info.status;
        s->stale = s->from_head;
        mp_http_close(s->h); s->h = NULL; s->err = MP_E_PROTO;
        return 0;
    }
    s->err = 0;
    return 1;
}

static int resume(mp_stream *s)
{
    if (s->length <= 0 || s->retries >= 3 || s->err == MP_E_CANCEL || s->stale) return 0;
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
    if (s->head && off >= s->base && off < s->base + (long long)s->head->len) {   /* in memory: nothing to ask yet */
        mp_http_close(s->h); s->h = NULL;
        s->pending = 1;
        return 1;
    }
    mp_head_free(s->head); s->head = NULL;
    s->base = 0;
    s->pending = 0;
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
    if (s->head) {
        long long end = s->base + (long long)s->head->len;
        if (s->off < end) {
            got = (size_t)(end - s->off);
            if (got > n) got = n;
            memcpy(buf, s->head->data + (s->off - s->base), got);
            s->off += (long long)got;
        }
        if (s->off >= end && got < n) { mp_head_free(s->head); s->head = NULL; }
    }
    while (got < n) {
        long r;
        if (!s->h) {
            if (s->err) { if (resume(s)) continue; break; }
            if (!s->pending || (s->length > 0 && s->off >= s->length)) break;
            s->pending = 0;                     /* the head is used up: ask for what follows */
            if (!reopen(s)) break;
            continue;
        }
        r = mp_http_read(s->h, (char *)buf + got, n - got);
        if (r > 0) { got += (size_t)r; s->off += r; s->bytes += r; s->retries = 0; continue; }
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
    mp_head_free(s->head); s->head = NULL;
}
