/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Minimal HTTP/1.1 client on OpenSSL. Persistent connections and TLS session resumption. Error texts never contain
 * addresses, host names, paths or tokens: they end up in the diagnostics file. */
#ifndef MP_NET_H
#define MP_NET_H
#include <stddef.h>

typedef enum {
    MP_OK = 0, MP_E_URL, MP_E_DNS, MP_E_CLEARTEXT, MP_E_CONNECT, MP_E_TLS, MP_E_VERIFY,
    MP_E_TIMEOUT, MP_E_CANCEL, MP_E_PROTO, MP_E_TRUNCATED, MP_E_IO
} mp_err;

typedef struct {
    const char *ca_file;      /* CA list in PEM format */
    int timeout_ms;           /* longest time without progress (connect, read, write) */
} mp_net_cfg;

typedef struct {
    int err;                  /* mp_err */
    int status;               /* HTTP code, 0 if none arrived */
    int tls;                  /* 1 if the request uses TLS */
    int handshake_ms;         /* duration of SSL_connect (0 if the connection was already open) */
    int reused;               /* 1 = persistent connection reused */
    int connected;            /* 1 = a TCP connection was there (made now or reused) */
    int resumed;              /* 1 = TLS session resumed */
    char version[16];
    char cipher[64];
    char detail[96];          /* reason of a verification or OpenSSL error */
} mp_netinfo;

typedef struct mp_http mp_http;

/* cancel: pointer to an int that another thread sets to 1 to interrupt (NULL = cannot be cancelled).
 * headers: extra "Name: value\r\n" lines. Returns NULL if no HTTP response is obtained. */
mp_http *mp_http_open(const mp_net_cfg *cfg, const char *method, const char *url, const char *headers,
                      const void *body, size_t body_len, int *cancel, mp_netinfo *info);
/* >0 bytes read, 0 body ended correctly, <0 -mp_err */
long mp_http_read(mp_http *h, void *buf, size_t n);
long long mp_http_length(const mp_http *h);      /* Content-Length, -1 if unknown */
int mp_http_chunked(const mp_http *h);           /* 1 = the end of the body is marked */
/* size of the whole resource declared by Content-Range, -1 if the response has none */
long long mp_http_total(const mp_http *h);
/* ETag, or else Last-Modified, of the response ("" if neither): tells whether two answers are about the same file */
const char *mp_http_validator(const mp_http *h);
void mp_http_close(mp_http *h);
/* for the diagnostics: name and version of the linked TLS library, and handshake times since the launch */
const char *mp_net_tls_library(void);
void mp_net_stats(char *out, size_t cap);
/* closes the idle connections (network change); those in use now are closed instead of kept when they finish */
void mp_net_flush(void);
/* 1 = network error (worth retrying or reconnecting) */
int mp_err_is_network(int err);
const char *mp_err_text(int err);
int mp_ip_is_private(const char *numeric_ip);
#endif
