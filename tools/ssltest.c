// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Checks the TLS library where it runs. Usage: ssltest cacert.pem [host ...]
// Lines starting with "same" depend on the library only: phone and computer must print the same.
#include <stdio.h>
#include <string.h>
#include <pthread.h>
#include <netdb.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/x509.h>
#include <openssl/bn.h>
#include <openssl/hmac.h>
#include <openssl/rand.h>

static unsigned char in[5000];
static int failed;
static void out(const char *name, const unsigned char *p, size_t n)
{
    unsigned char d[32]; unsigned l = 0;
    EVP_Digest(p, n, d, &l, EVP_sha256(), NULL);
    printf("same %-22s ", name);
    for (int i = 0; i < 12; i++) printf("%02x", d[i]);
    printf("\n"); fflush(stdout);
}
static void check(const char *name, int ok) { printf("%s %s\n", ok ? "ok  " : "FAIL", name); fflush(stdout); if (!ok) failed = 1; }

static void digests(void)
{
    const char *n[] = { "sha1", "sha256", "sha384", "sha512", "sha3-256" };
    for (int k = 0; k < 5; k++) {
        unsigned char acc[64] = {0};
        for (int len = 0; len < 600; len += 7) {
            unsigned char d[64]; unsigned l = 0;
            EVP_Digest(in + len % 5, (size_t)len, d, &l, EVP_get_digestbyname(n[k]), NULL);
            for (unsigned i = 0; i < l; i++) acc[i] = (unsigned char)(acc[i] * 3 ^ d[i]);
        }
        out(n[k], acc, sizeof acc);
    }
    unsigned char m[64]; unsigned l = 0;
    HMAC(EVP_sha256(), in, 40, in + 100, 1000, m, &l); out("hmac-sha256", m, l);
}

static void ciphers(void)
{
    const char *n[] = { "aes-128-gcm", "aes-256-gcm", "chacha20-poly1305", "aes-128-cbc", "aes-256-ctr" };
    for (int k = 0; k < 5; k++) {
        const EVP_CIPHER *c = EVP_get_cipherbyname(n[k]);
        int aead = k < 3, good = 1;
        static unsigned char all[80000]; size_t used = 0;
        for (int len = 1; len < 4200; len = len * 2 + 3) {
            unsigned char e[5000], p[5000], tag[16] = {0}; int a = 0, b = 0, x = 0, y = 0;
            EVP_CIPHER_CTX *q = EVP_CIPHER_CTX_new();
            EVP_EncryptInit_ex(q, c, NULL, in + 7, in + 50);
            if (aead) EVP_EncryptUpdate(q, NULL, &a, in, 13);
            EVP_EncryptUpdate(q, e, &a, in + 3, len); EVP_EncryptFinal_ex(q, e + a, &b);
            if (aead) EVP_CIPHER_CTX_ctrl(q, EVP_CTRL_AEAD_GET_TAG, 16, tag);
            EVP_CIPHER_CTX_reset(q);
            EVP_DecryptInit_ex(q, c, NULL, in + 7, in + 50);
            if (aead) { EVP_DecryptUpdate(q, NULL, &x, in, 13); EVP_CIPHER_CTX_ctrl(q, EVP_CTRL_AEAD_SET_TAG, 16, tag); }
            EVP_DecryptUpdate(q, p, &x, e, a + b);
            if (EVP_DecryptFinal_ex(q, p + x, &y) != 1 || x + y != len || memcmp(p, in + 3, (size_t)len)) good = 0;
            EVP_CIPHER_CTX_free(q);
            memcpy(all + used, e, (size_t)(a + b)); used += (size_t)(a + b); memcpy(all + used, tag, 16); used += 16;
        }
        out(n[k], all, used); check(n[k], good);
    }
}

static void numbers(void)
{
    BN_CTX *c = BN_CTX_new(); unsigned char b[600] = {0};
    for (int bits = 512; bits <= 4096; bits *= 2) {
        BIGNUM *m = BN_bin2bn(in + 11, bits / 8, NULL), *g = BN_bin2bn(in + 900, bits / 8 - 1, NULL), *e = BN_bin2bn(in + 1700, 32, NULL), *r = BN_new();
        BN_set_bit(m, 0); BN_set_bit(m, bits - 1);
        BN_mod_exp(r, g, e, m, c); memset(b, 0, sizeof b); BN_bn2bin(r, b);
        char t[32]; snprintf(t, sizeof t, "modexp %d", bits); out(t, b, sizeof b);
        BN_free(m); BN_free(g); BN_free(e); BN_free(r);
    }
    BN_CTX_free(c);
    EVP_PKEY *a = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, in, 32), *z = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, in + 64, 32);
    unsigned char s1[32] = {0}, s2[32] = {1}; size_t l = 32;
    EVP_PKEY_CTX *x = EVP_PKEY_CTX_new(a, NULL); EVP_PKEY_derive_init(x); EVP_PKEY_derive_set_peer(x, z); EVP_PKEY_derive(x, s1, &l); EVP_PKEY_CTX_free(x);
    l = 32; x = EVP_PKEY_CTX_new(z, NULL); EVP_PKEY_derive_init(x); EVP_PKEY_derive_set_peer(x, a); EVP_PKEY_derive(x, s2, &l); EVP_PKEY_CTX_free(x);
    out("x25519", s1, 32); check("x25519 both sides agree", !memcmp(s1, s2, 32));
    EVP_PKEY_free(a); EVP_PKEY_free(z);
}

static void keys(void)              // sign and verify with new keys: P-256, P-384, RSA 2048
{
    for (int k = 0; k < 3; k++) {
        EVP_PKEY *p = NULL; EVP_PKEY_CTX *c = EVP_PKEY_CTX_new_id(k == 2 ? EVP_PKEY_RSA : EVP_PKEY_EC, NULL);
        EVP_PKEY_keygen_init(c);
        if (k == 2) EVP_PKEY_CTX_set_rsa_keygen_bits(c, 2048);
        else EVP_PKEY_CTX_set_ec_paramgen_curve_nid(c, k ? NID_secp384r1 : NID_X9_62_prime256v1);
        EVP_PKEY_keygen(c, &p); EVP_PKEY_CTX_free(c);
        unsigned char s[600]; size_t l = sizeof s; int ok = 0, bad = 1;
        EVP_MD_CTX *m = EVP_MD_CTX_new();
        if (p && EVP_DigestSignInit(m, NULL, EVP_sha256(), NULL, p) == 1 && EVP_DigestSign(m, s, &l, in, 999) == 1) {
            EVP_MD_CTX_reset(m); EVP_DigestVerifyInit(m, NULL, EVP_sha256(), NULL, p); ok = EVP_DigestVerify(m, s, l, in, 999) == 1;
            EVP_MD_CTX_reset(m); EVP_DigestVerifyInit(m, NULL, EVP_sha256(), NULL, p); bad = EVP_DigestVerify(m, s, l, in, 998) == 1;
        }
        EVP_MD_CTX_free(m); EVP_PKEY_free(p); ERR_clear_error();
        check(k == 0 ? "ecdsa p-256" : k == 1 ? "ecdsa p-384" : "rsa 2048", ok && !bad);
    }
}

static void authorities(const char *file)      // every self-signed authority must verify: RSA and ECDSA of real certificates
{
    BIO *b = BIO_new_file(file, "r"); X509 *x; int n = 0, good = 0;
    while (b && (x = PEM_read_bio_X509(b, NULL, NULL, NULL))) { n++; good += X509_verify(x, X509_get0_pubkey(x)) == 1; X509_free(x); }
    BIO_free(b); ERR_clear_error();
    printf("same authorities %d, verified %d\n", n, good); fflush(stdout);
}

static SSL_CTX *ctx;
static void *connect_to(void *arg)
{
    const char *host = arg; struct addrinfo h = {0}, *r = NULL; h.ai_socktype = SOCK_STREAM;
    int ok = 0, status = 0; struct timeval t0, t1; const char *v = "-", *c = "-"; long verify = -1;
    SSL *s = SSL_new(ctx);
    if (!getaddrinfo(host, "443", &h, &r)) {
        int fd = socket(r->ai_family, SOCK_STREAM, 0);
        struct timeval to = { 15, 0 }; setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &to, sizeof to);
        if (!connect(fd, r->ai_addr, r->ai_addrlen)) {
            SSL_set_fd(s, fd); SSL_set_tlsext_host_name(s, host); SSL_set1_host(s, host);
            gettimeofday(&t0, NULL);
            if (SSL_connect(s) == 1) {
                gettimeofday(&t1, NULL); char q[300], a[2048]; int n, got = 0;
                verify = SSL_get_verify_result(s); v = SSL_get_version(s); c = SSL_get_cipher(s);
                snprintf(q, sizeof q, "GET / HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n", host);
                SSL_write(s, q, (int)strlen(q));
                while ((n = SSL_read(s, a, sizeof a - 1)) > 0) { if (!got) { a[n] = 0; sscanf(a, "HTTP/1.1 %d", &status); } got += n; }
                ok = verify == X509_V_OK && status > 0;
                printf("     %s: %s %s, handshake %ld ms, HTTP %d, %d bytes\n", host, v, c, (long)((t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_usec - t0.tv_usec) / 1000), status, got);
            }
        }
        close(fd); freeaddrinfo(r);
    }
    SSL_free(s); ERR_clear_error();
    return ok ? (void *)1 : NULL;
}

int main(int argc, char **argv)
{
    if (argc < 2) return 2;
    printf("%s\n", OpenSSL_version(OPENSSL_VERSION));
    unsigned x = 12345; for (size_t i = 0; i < sizeof in; i++) { x = x * 1103515245u + 12345u; in[i] = (unsigned char)(x >> 16); }
    // the crash of the first build: several threads asking for the first connection at once
    ctx = SSL_CTX_new(TLS_client_method());
    SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION); SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
    check("authorities loaded", SSL_CTX_load_verify_locations(ctx, argv[1], NULL) == 1);
    digests(); ciphers(); numbers(); keys(); authorities(argv[1]);
    for (int round = 0; round < 2 && argc > 2; round++) {
        pthread_t t[8]; int n = argc - 2 > 4 ? 4 : argc - 2, good = 0;
        for (int i = 0; i < n * 2; i++) pthread_create(&t[i], NULL, connect_to, argv[2 + i % n]);
        for (int i = 0; i < n * 2; i++) { void *r = NULL; pthread_join(t[i], &r); good += r != NULL; }
        check("connections at the same time", good == n * 2);
    }
    SSL_CTX_free(ctx);
    printf(failed ? "FAILED\n" : "ALL OK\n");
    return failed;
}
