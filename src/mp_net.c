/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_net.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <openssl/crypto.h>
#include <openssl/err.h>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

#define HDR_MAX 32768

struct mp_http {
    int fd;
    SSL *ssl;
    int timeout_ms;
    int *cancel;
    unsigned char buf[16384];
    size_t pos, fill;
    long long length, remaining;   /* body: -1 = until the connection closes */
    int chunked, chunk_done, done;
    long long chunk_left;
    long long total;               /* Content-Range */
    char validator[96];            /* ETag or Last-Modified */
    char key[512];                 /* scheme|port|host|CA list: identity for reuse */
    int keep;                      /* the server allows the connection to be reused */
    unsigned epoch;                /* flushes before it was made */
};

/* idle connections and TLS sessions: never touched by the audio callback */
#define POOL 6
#define SESSIONS 6
#define IDLE_MS 15000
static pthread_mutex_t pool_mu = PTHREAD_MUTEX_INITIALIZER;
static struct { mp_http *h; long long since; } pool[POOL];
static struct { char key[512]; SSL_SESSION *s; } sessions[SESSIONS];
static int session_next, key_index = -1;
static unsigned flushes;       /* under pool_mu */
/* completed handshakes, for the diagnostics: [0] full, [1] resumed (under pool_mu) */
static struct { unsigned n; long long total_ms; int max_ms; } shakes[2];

static long long now_ms(void);

static void destroy(mp_http *h)
{
    if (h->ssl) {
        /* without this OpenSSL considers the session no longer resumable */
        SSL_set_shutdown(h->ssl, SSL_SENT_SHUTDOWN | SSL_RECEIVED_SHUTDOWN);
        SSL_free(h->ssl);
    }
    if (h->fd >= 0) close(h->fd);
    free(h);
}

void mp_net_flush(void)
{
    int i;
    pthread_mutex_lock(&pool_mu);
    flushes++;
    for (i = 0; i < POOL; i++) if (pool[i].h) { destroy(pool[i].h); pool[i].h = NULL; }
    pthread_mutex_unlock(&pool_mu);
}

static mp_http *pool_take(const char *key)
{
    mp_http *r = NULL;
    long long t = now_ms();
    int i;
    pthread_mutex_lock(&pool_mu);
    for (i = 0; i < POOL && !r; i++) {
        struct pollfd p;
        if (!pool[i].h) continue;
        p.fd = pool[i].h->fd; p.events = POLLIN; p.revents = 0;
        /* expired, or already closed by the server (the socket is readable) */
        if (t - pool[i].since > IDLE_MS || poll(&p, 1, 0) != 0) { destroy(pool[i].h); pool[i].h = NULL; continue; }
        if (!strcmp(pool[i].h->key, key)) { r = pool[i].h; pool[i].h = NULL; }
    }
    pthread_mutex_unlock(&pool_mu);
    return r;
}

static void pool_put(mp_http *h)
{
    int i, slot = 0;
    h->cancel = NULL;
    pthread_mutex_lock(&pool_mu);
    if (h->epoch != flushes) {           /* made on the network left behind */
        pthread_mutex_unlock(&pool_mu);
        destroy(h);
        return;
    }
    for (i = 0; i < POOL; i++) {
        if (!pool[i].h) { slot = i; break; }
        if (pool[i].since < pool[slot].since) slot = i;
    }
    if (pool[slot].h) destroy(pool[slot].h);
    pool[slot].h = h;
    pool[slot].since = now_ms();
    pthread_mutex_unlock(&pool_mu);
}

/* OpenSSL calls this when it receives a session ticket (with TLS 1.3 also after the handshake) */
static int on_session(SSL *ssl, SSL_SESSION *sess)
{
    const char *key = SSL_get_ex_data(ssl, key_index);
    int i;
    if (!key) return 0;
    pthread_mutex_lock(&pool_mu);
    for (i = 0; i < SESSIONS; i++) if (sessions[i].s && !strcmp(sessions[i].key, key)) break;
    if (i == SESSIONS) i = session_next++ % SESSIONS;
    SSL_SESSION_free(sessions[i].s);
    sessions[i].s = sess;
    snprintf(sessions[i].key, sizeof sessions[i].key, "%s", key);
    pthread_mutex_unlock(&pool_mu);
    return 1;                                /* the reference stays ours */
}

static void session_apply(SSL *ssl, const char *key)
{
    int i;
    pthread_mutex_lock(&pool_mu);
    for (i = 0; i < SESSIONS; i++)
        if (sessions[i].s && !strcmp(sessions[i].key, key)) { SSL_set_session(ssl, sessions[i].s); break; }
    pthread_mutex_unlock(&pool_mu);
}

int mp_err_is_network(int e)
{
    return e == MP_E_DNS || e == MP_E_CONNECT || e == MP_E_TLS || e == MP_E_TIMEOUT || e == MP_E_TRUNCATED || e == MP_E_IO;
}

const char *mp_err_text(int e)
{
    static const char *t[] = { "ok", "invalid address", "name not resolved", "cleartext HTTP refused outside the local network",
        "connection failed", "TLS error", "certificate rejected", "timed out", "cancelled",
        "invalid response", "response interrupted", "network error" };
    return (e >= 0 && e <= MP_E_IO) ? t[e] : "error";
}

static int ip4_private(const unsigned char *a)
{
    return a[0] == 10 || a[0] == 127 || (a[0] == 192 && a[1] == 168) || (a[0] == 172 && (a[1] & 0xf0) == 16) ||
           (a[0] == 169 && a[1] == 254);
}

static int sa_private(const struct sockaddr *sa)
{
    if (sa->sa_family == AF_INET)
        return ip4_private((const unsigned char *)&((const struct sockaddr_in *)sa)->sin_addr);
    if (sa->sa_family == AF_INET6) {
        const unsigned char *a = ((const struct sockaddr_in6 *)sa)->sin6_addr.s6_addr;
        static const unsigned char map[12] = { 0,0,0,0,0,0,0,0,0,0,0xff,0xff }, lo[16] = { [15] = 1 };
        if (!memcmp(a, map, 12)) return ip4_private(a + 12);
        return !memcmp(a, lo, 16) || (a[0] & 0xfe) == 0xfc || (a[0] == 0xfe && (a[1] & 0xc0) == 0x80);
    }
    return 0;
}

int mp_ip_is_private(const char *ip)
{
    struct in_addr v4;
    struct in6_addr v6;
    struct sockaddr_in s4; struct sockaddr_in6 s6;
    if (inet_pton(AF_INET, ip, &v4) == 1) {
        memset(&s4, 0, sizeof s4); s4.sin_family = AF_INET; s4.sin_addr = v4; return sa_private((struct sockaddr *)&s4);
    }
    if (inet_pton(AF_INET6, ip, &v6) == 1) {
        memset(&s6, 0, sizeof s6); s6.sin6_family = AF_INET6; s6.sin6_addr = v6; return sa_private((struct sockaddr *)&s6);
    }
    return 0;
}

static long long now_ms(void)
{
    struct timeval tv;                 /* clock_gettime does not exist on iOS 6 */
    gettimeofday(&tv, NULL);
    return (long long)tv.tv_sec * 1000 + tv.tv_usec / 1000;
}

static int cancelled(const int *c) { return c && __atomic_load_n(c, __ATOMIC_ACQUIRE); }

/* waits on the socket in 100 ms slices so that it can be cancelled */
static int wait_fd(int fd, short ev, int timeout_ms, const int *cancel)
{
    long long end = now_ms() + timeout_ms;
    for (;;) {
        struct pollfd p = { fd, ev, 0 };
        int r;
        if (cancelled(cancel)) return MP_E_CANCEL;
        r = poll(&p, 1, 100);
        if (r > 0) return MP_OK;
        if (r < 0 && errno != EINTR) return MP_E_IO;
        if (now_ms() >= end) return MP_E_TIMEOUT;
    }
}

/* one TLS context per CA list: parsing 150 certificates on every request is too expensive on the 3GS */
static SSL_CTX *get_ctx(const char *ca_file)
{
    static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
    static SSL_CTX *ctx;
    static char path[1024];
    SSL_CTX *r = NULL;
    pthread_mutex_lock(&mu);
    if (ctx && !strcmp(path, ca_file)) r = ctx;
    else {
        SSL_CTX *c = SSL_CTX_new(TLS_client_method());
        if (c && SSL_CTX_set_min_proto_version(c, TLS1_2_VERSION) == 1 && SSL_CTX_load_verify_locations(c, ca_file, NULL) == 1) {
            SSL_CTX_set_verify(c, SSL_VERIFY_PEER, NULL);
            SSL_CTX_set_session_cache_mode(c, SSL_SESS_CACHE_CLIENT | SSL_SESS_CACHE_NO_INTERNAL_STORE);
            SSL_CTX_sess_set_new_cb(c, on_session);
            if (key_index < 0) key_index = SSL_get_ex_new_index(0, NULL, NULL, NULL, NULL);
            /* the previous context stays valid for the open connections (reference count) */
            SSL_CTX_free(ctx);
            ctx = r = c;
            snprintf(path, sizeof path, "%s", ca_file);
        } else SSL_CTX_free(c);
    }
    if (r) SSL_CTX_up_ref(r);
    pthread_mutex_unlock(&mu);
    return r;
}

/* handles WANT_READ / WANT_WRITE; returns MP_OK if the call must be retried */
static int ssl_wait(mp_http *h, int ret)
{
    int e = SSL_get_error(h->ssl, ret);
    if (e == SSL_ERROR_WANT_READ) return wait_fd(h->fd, POLLIN, h->timeout_ms, h->cancel);
    if (e == SSL_ERROR_WANT_WRITE) return wait_fd(h->fd, POLLOUT, h->timeout_ms, h->cancel);
    return MP_E_IO;
}

/* raw bytes: >0, 0 closed, <0 -mp_err */
static long raw_read(mp_http *h, void *buf, size_t n)
{
    for (;;) {
        int w;
        if (cancelled(h->cancel)) return -MP_E_CANCEL;
        if (h->ssl) {
            int r;
            ERR_clear_error();
            r = SSL_read(h->ssl, buf, (int)n);
            if (r > 0) return r;
            if (SSL_get_error(h->ssl, r) == SSL_ERROR_ZERO_RETURN) return 0;
            if ((w = ssl_wait(h, r)) != MP_OK) return -w;
        } else {
            long r = recv(h->fd, buf, n, 0);
            if (r >= 0) return r;
            if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) return -MP_E_IO;
            if ((w = wait_fd(h->fd, POLLIN, h->timeout_ms, h->cancel)) != MP_OK) return -w;
        }
    }
}

static int raw_write(mp_http *h, const void *data, size_t n)
{
    const char *p = data;
    while (n) {
        long r;
        int w = MP_OK;
        if (h->ssl) {
            ERR_clear_error();
            r = SSL_write(h->ssl, p, (int)n);
            if (r <= 0) w = ssl_wait(h, (int)r);
        } else {
            r = send(h->fd, p, n, 0);
            if (r < 0) w = (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) ?
                           wait_fd(h->fd, POLLOUT, h->timeout_ms, h->cancel) : MP_E_IO;
        }
        if (w != MP_OK) return w;
        if (r > 0) { p += r; n -= (size_t)r; }
    }
    return MP_OK;
}

static long buf_read(mp_http *h, void *out, size_t n)
{
    if (h->pos == h->fill) {
        long r;
        if (n >= sizeof h->buf) return raw_read(h, out, n);
        r = raw_read(h, h->buf, sizeof h->buf);
        if (r <= 0) return r;
        h->pos = 0; h->fill = (size_t)r;
    }
    if (n > h->fill - h->pos) n = h->fill - h->pos;
    memcpy(out, h->buf + h->pos, n);
    h->pos += n;
    return (long)n;
}

/* one line terminated by LF, without CR/LF. Returns the length or -mp_err */
static long read_line(mp_http *h, char *line, size_t cap)
{
    size_t n = 0;
    for (;;) {
        char c;
        long r = buf_read(h, &c, 1);
        if (r == 0) return -MP_E_TRUNCATED;
        if (r < 0) return r;
        if (c == '\n') break;
        if (n + 1 >= cap) return -MP_E_PROTO;
        line[n++] = c;
    }
    if (n && line[n - 1] == '\r') n--;
    line[n] = 0;
    return (long)n;
}

static int parse_url(const char *url, int *tls, char *host, size_t hcap, char *port, size_t pcap, const char **path)
{
    const char *p, *e, *c;
    size_t hl;
    if (!strncasecmp(url, "https://", 8)) { *tls = 1; p = url + 8; }
    else if (!strncasecmp(url, "http://", 7)) { *tls = 0; p = url + 7; }
    else return 0;
    if (strpbrk(url, "\r\n ")) return 0;
    e = p + strcspn(p, "/?");
    *path = e;
    if (*p == '[') {
        c = memchr(p, ']', (size_t)(e - p));
        if (!c) return 0;
        hl = (size_t)(c - p - 1); p++; c++;
    } else {
        c = memchr(p, ':', (size_t)(e - p));
        if (!c) c = e;
        hl = (size_t)(c - p);
    }
    if (!hl || hl >= hcap || memchr(p, '@', hl)) return 0;
    memcpy(host, p, hl); host[hl] = 0;
    if (c < e && *c == ':') {
        size_t pl = (size_t)(e - c - 1);
        if (!pl || pl >= pcap) return 0;
        memcpy(port, c + 1, pl); port[pl] = 0;
    } else snprintf(port, pcap, "%s", *tls ? "443" : "80");
    return 1;
}

static int is_ip_literal(const char *host)
{
    unsigned char a[16];
    return inet_pton(AF_INET, host, a) == 1 || inet_pton(AF_INET6, host, a) == 1;
}

static int tcp_connect(mp_http *h, const char *host, const char *port, int tls)
{
    struct addrinfo hints, *res = NULL, *a;
    int err = MP_E_CONNECT, private_seen = 0;
    memset(&hints, 0, sizeof hints);
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host, port, &hints, &res) != 0 || !res) return MP_E_DNS;
    for (a = res; a; a = a->ai_next) {
        int fd, one = 1, soerr = 0;
        socklen_t sl = sizeof soerr;
        if (!tls && !sa_private(a->ai_addr)) continue;
        private_seen = 1;
        fd = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
        if (fd < 0) continue;
#ifdef SO_NOSIGPIPE
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
#else
        (void)one;
#endif
        fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
        if (connect(fd, a->ai_addr, a->ai_addrlen) == 0) err = MP_OK;
        else if (errno == EINPROGRESS) {
            err = wait_fd(fd, POLLOUT, h->timeout_ms, h->cancel);
            if (err == MP_OK && (getsockopt(fd, SOL_SOCKET, SO_ERROR, &soerr, &sl) || soerr)) err = MP_E_CONNECT;
        } else err = MP_E_CONNECT;
        if (err == MP_OK) { h->fd = fd; break; }
        close(fd);
        if (err == MP_E_CANCEL) break;
    }
    freeaddrinfo(res);
    if (!tls && !private_seen) return MP_E_CLEARTEXT;
    return err;
}

static void shake_count(int resumed, int ms)
{
    pthread_mutex_lock(&pool_mu);
    shakes[!!resumed].n++;
    shakes[!!resumed].total_ms += ms;
    if (ms > shakes[!!resumed].max_ms) shakes[!!resumed].max_ms = ms;
    pthread_mutex_unlock(&pool_mu);
}

const char *mp_net_tls_library(void) { return OpenSSL_version(OPENSSL_VERSION); }

void mp_net_stats(char *out, size_t cap)
{
    pthread_mutex_lock(&pool_mu);
    snprintf(out, cap, "TLS handshakes: %u full (average %lld ms, max %d), %u resumed (average %lld ms, max %d)",
             shakes[0].n, shakes[0].n ? shakes[0].total_ms / shakes[0].n : 0, shakes[0].max_ms,
             shakes[1].n, shakes[1].n ? shakes[1].total_ms / shakes[1].n : 0, shakes[1].max_ms);
    pthread_mutex_unlock(&pool_mu);
}

static int tls_start(mp_http *h, const char *host, const char *ca_file, mp_netinfo *info)
{
    SSL_CTX *ctx = get_ctx(ca_file);
    long long t0;
    int ip = is_ip_literal(host), ok;
    if (!ctx) { snprintf(info->detail, sizeof info->detail, "CA list cannot be read"); return MP_E_TLS; }
    h->ssl = SSL_new(ctx);
    SSL_CTX_free(ctx);
    if (!h->ssl) return MP_E_TLS;
    ok = ip ? X509_VERIFY_PARAM_set1_ip_asc(SSL_get0_param(h->ssl), host)
            : (SSL_set1_host(h->ssl, host) && SSL_set_tlsext_host_name(h->ssl, host));
    if (!ok || SSL_set_fd(h->ssl, h->fd) != 1) return MP_E_TLS;
    SSL_set_ex_data(h->ssl, key_index, h->key);
    session_apply(h->ssl, h->key);
    t0 = now_ms();
    for (;;) {
        int r, w;
        ERR_clear_error();
        r = SSL_connect(h->ssl);
        if (r == 1) break;
        w = ssl_wait(h, r);
        if (w == MP_OK) continue;
        info->handshake_ms = (int)(now_ms() - t0);
        if (SSL_get_verify_result(h->ssl) != X509_V_OK) {
            snprintf(info->detail, sizeof info->detail, "%s", X509_verify_cert_error_string(SSL_get_verify_result(h->ssl)));
            return MP_E_VERIFY;
        }
        if (w == MP_E_TIMEOUT || w == MP_E_CANCEL) return w;
        {
            const char *why = ERR_reason_error_string(ERR_peek_last_error());
            snprintf(info->detail, sizeof info->detail, "%s", why ? why : "handshake interrotto");
        }
        return MP_E_TLS;
    }
    info->handshake_ms = (int)(now_ms() - t0);
    if (SSL_get_verify_result(h->ssl) != X509_V_OK) return MP_E_VERIFY;
    info->resumed = SSL_session_reused(h->ssl);
    shake_count(info->resumed, info->handshake_ms);
    snprintf(info->version, sizeof info->version, "%s", SSL_get_version(h->ssl));
    snprintf(info->cipher, sizeof info->cipher, "%s", SSL_get_cipher_name(h->ssl));
    return MP_OK;
}

static int read_head(mp_http *h, int *status)
{
    char line[8192];
    size_t total = 0;
    for (;;) {
        long n = read_line(h, line, sizeof line);
        long long length = -1;
        int chunked = 0;
        if (n < 0) return (int)-n;
        if (strncmp(line, "HTTP/1.", 7) || n < 12) return MP_E_PROTO;
        *status = atoi(line + 9);
        h->keep = line[7] == '1';
        h->total = -1;
        h->validator[0] = 0;
        for (;;) {
            char *v;
            n = read_line(h, line, sizeof line);
            if (n < 0) return (int)-n;
            if (!n) break;
            if ((total += (size_t)n) > HDR_MAX) return MP_E_PROTO;
            v = strchr(line, ':');
            if (!v) continue;
            *v++ = 0;
            while (*v == ' ' || *v == '\t') v++;
            if (!strcasecmp(line, "Content-Length")) {
                char *end;
                length = strtoll(v, &end, 10);
                if (end == v || *end || length < 0) return MP_E_PROTO;
            } else if (!strcasecmp(line, "Transfer-Encoding")) {
                if (strcasecmp(v, "chunked")) return MP_E_PROTO;
                chunked = 1;
            } else if (!strcasecmp(line, "Content-Range")) {
                const char *slash = strchr(v, '/');
                if (slash && slash[1] != '*') h->total = strtoll(slash + 1, NULL, 10);
            } else if (!strcasecmp(line, "ETag")) {
                snprintf(h->validator, sizeof h->validator, "%s", v);
            } else if (!strcasecmp(line, "Last-Modified")) {
                if (!h->validator[0]) snprintf(h->validator, sizeof h->validator, "%s", v);
            } else if (!strcasecmp(line, "Connection")) {
                if (!strcasecmp(v, "close")) h->keep = 0;
            }
        }
        if (*status >= 100 && *status < 200) continue;
        h->chunked = chunked;
        h->length = chunked ? -1 : length;
        h->remaining = h->length;
        if (*status == 204 || *status == 304) { h->done = 1; h->length = 0; }
        if (!chunked && length == 0) h->done = 1;
        if (!chunked && length < 0 && !h->done) h->keep = 0;
        return MP_OK;
    }
}

mp_http *mp_http_open(const mp_net_cfg *cfg, const char *method, const char *url, const char *headers,
                      const void *body, size_t body_len, int *cancel, mp_netinfo *info)
{
    mp_netinfo tmp;
    char host[256], port[8], key[512], *req;
    const char *path;
    int tls, err, n, attempt;
    size_t cap;
    mp_http *h;
    if (!info) info = &tmp;
    memset(info, 0, sizeof *info);
    if (!parse_url(url, &tls, host, sizeof host, port, sizeof port, &path)) { info->err = MP_E_URL; return NULL; }
    info->tls = tls;
    snprintf(key, sizeof key, "%d|%s|%s|%s", tls, port, host, tls && cfg->ca_file ? cfg->ca_file : "");
    cap = strlen(path) + (headers ? strlen(headers) : 0) + 640;
    req = malloc(cap);
    if (!req) { info->err = MP_E_IO; return NULL; }
    n = snprintf(req, cap, "%s %s%s HTTP/1.1\r\nHost: %s%s%s:%s\r\nConnection: keep-alive\r\nAccept-Encoding: identity\r\n%s",
                 method, *path == '/' ? "" : "/", path, strchr(host, ':') ? "[" : "", host, strchr(host, ':') ? "]" : "",
                 port, headers ? headers : "");
    if (body_len || !strcmp(method, "POST") || !strcmp(method, "PUT"))
        n += snprintf(req + n, cap - (size_t)n, "Content-Length: %lu\r\n", (unsigned long)body_len);
    n += snprintf(req + n, cap - (size_t)n, "\r\n");

    /* a reused connection may have died meanwhile: in that case retry once with a new one */
    for (attempt = 0; attempt < 2; attempt++) {
        int reused = 0;
        h = attempt ? NULL : pool_take(key);
        if (h) reused = 1;
        else {
            h = calloc(1, sizeof *h);
            if (!h) { info->err = MP_E_IO; break; }
            h->fd = -1;
            snprintf(h->key, sizeof h->key, "%s", key);
            pthread_mutex_lock(&pool_mu);
            h->epoch = flushes;
            pthread_mutex_unlock(&pool_mu);
        }
        h->cancel = cancel;
        h->timeout_ms = cfg->timeout_ms > 0 ? cfg->timeout_ms : 20000;
        h->pos = h->fill = 0;
        h->chunked = h->chunk_done = h->done = h->keep = 0;
        h->chunk_left = 0; h->length = h->remaining = -1;
        info->reused = reused;
        info->status = 0;
        info->connected = reused;
        err = MP_OK;
        if (!reused) {
            err = tcp_connect(h, host, port, tls);
            info->connected = err == MP_OK;
            if (err == MP_OK && tls) err = tls_start(h, host, cfg->ca_file, info);
        }
        if (err == MP_OK) err = raw_write(h, req, (size_t)n);
        if (err == MP_OK && body_len) err = raw_write(h, body, body_len);
        if (err == MP_OK) err = read_head(h, &info->status);
        if (err == MP_OK) { free(req); return h; }
        info->err = err;
        destroy(h);
        if (!reused || err == MP_E_CANCEL) break;
        info->err = 0;
    }
    free(req);
    return NULL;
}

long mp_http_read(mp_http *h, void *out, size_t n)
{
    long r;
    if (!n) return 0;
    if (h->done) return 0;
    if (h->chunked) {
        char line[1024];
        if (h->chunk_left == 0) {
            char *end;
            if (h->chunk_done) {
                r = read_line(h, line, sizeof line);
                if (r < 0) return r;
                if (r != 0) return -MP_E_PROTO;
            }
            r = read_line(h, line, sizeof line);
            if (r < 0) return r;
            h->chunk_left = strtoll(line, &end, 16);
            if (end == line || h->chunk_left < 0 || (*end && *end != ';')) return -MP_E_PROTO;
            if (h->chunk_left == 0) {
                do { r = read_line(h, line, sizeof line); if (r < 0) return r; } while (r);
                h->done = 1;
                return 0;
            }
            h->chunk_done = 1;
        }
        if ((long long)n > h->chunk_left) n = (size_t)h->chunk_left;
        r = buf_read(h, out, n);
        if (r == 0) return -MP_E_TRUNCATED;
        if (r > 0) h->chunk_left -= r;
        return r;
    }
    if (h->remaining >= 0 && (long long)n > h->remaining) n = (size_t)h->remaining;
    r = buf_read(h, out, n);
    if (h->remaining >= 0) {
        if (r == 0) return -MP_E_TRUNCATED;
        if (r > 0 && (h->remaining -= r) == 0) h->done = 1;
    } else if (r == 0) h->done = 1;
    return r;
}

long long mp_http_length(const mp_http *h) { return h->length; }
int mp_http_chunked(const mp_http *h) { return h->chunked; }
long long mp_http_total(const mp_http *h) { return h->total; }
const char *mp_http_validator(const mp_http *h) { return h->validator; }

void mp_http_close(mp_http *h)
{
    if (!h) return;
    /* reused only if the body was read completely and nothing is left over */
    if (h->keep && h->done && h->pos == h->fill && !(h->ssl && SSL_pending(h->ssl)) && !cancelled(h->cancel)) pool_put(h);
    else destroy(h);
}
