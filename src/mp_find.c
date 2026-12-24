/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "mp_find.h"
#include "mp_find_fold.h"

struct mp_find {
    char *text;                     /* the folded entries, one after the other, fields separated by '\n' */
    size_t len, cap;
    size_t *at;
    int n, max;
};

/* one character and its length; a byte that is not UTF-8 stands for itself (value above any character) */
static uint32_t next_char(const unsigned char *s, int *len)
{
    int n = *s < 0x80 ? 1 : (*s & 0xE0) == 0xC0 ? 2 : (*s & 0xF0) == 0xE0 ? 3 : (*s & 0xF8) == 0xF0 ? 4 : 0, i;
    uint32_t c = n > 1 ? *s & (0x7F >> n) : *s;
    for (i = 1; i < n; i++) {
        if ((s[i] & 0xC0) != 0x80) { n = 0; break; }
        c = c << 6 | (s[i] & 0x3F);
    }
    if (!n) { *len = 1; return 0x110000u + *s; }
    *len = n;
    return c;
}

/* 1 = written as it is, 0 = dropped, -1 = see the table, otherwise the ASCII character that stands for it */
static int special(uint32_t c)
{
    if (c >= 'A' && c <= 'Z') return c + 32;
    if (c == '\t' || c == '\n' || c == '\r' || c == 0xA0 || c == 0x3000 || (c >= 0x2000 && c <= 0x200A)) return ' ';
    if (c < 0x80) return c == '`' ? '\'' : 1;
    /* combining marks (text in decomposed form), Hebrew points, Arabic vowel marks, invisible characters */
    if ((c >= 0x0300 && c <= 0x036F) || (c >= 0x0591 && c <= 0x05BD) || (c >= 0x064B && c <= 0x065F) ||
        c == 0x00AD || (c >= 0x200B && c <= 0x200F) || c == 0xFEFF) return 0;
    if (c == 0x2018 || c == 0x2019 || c == 0x201B || c == 0x2032 || c == 0x00B4 || c == 0x02BC || c == 0x02B9) return '\'';
    if (c == 0x201C || c == 0x201D || c == 0x201E || c == 0x00AB || c == 0x00BB) return '"';
    if ((c >= 0x2010 && c <= 0x2015) || c == 0x2212) return '-';
    if (c >= 0xFF01 && c <= 0xFF5E) {           /* full width forms */
        int a = (int)(c - 0xFEE0);
        return a >= 'A' && a <= 'Z' ? a + 32 : a == '`' ? '\'' : a;
    }
    return -1;
}

static const char *lookup(uint32_t c)
{
    size_t lo = 0, hi = sizeof kFold / sizeof *kFold;
    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        if (kFold[mid].cp == c) return kFold[mid].s;
        if (kFold[mid].cp < c) lo = mid + 1;
        else hi = mid;
    }
    return NULL;
}

size_t mp_find_fold(const char *in, char *out, size_t cap)
{
    const unsigned char *s = (const unsigned char *)(in ? in : "");
    size_t n = 0;
    if (!cap) return 0;
    while (*s) {
        int len, k;
        uint32_t c = next_char(s, &len);
        const char *add = (const char *)s;
        size_t add_len = (size_t)len;
        char one;
        k = special(c);
        if (k == 0) add_len = 0;
        else if (k > 1) { one = (char)k; add = &one; add_len = 1; }
        else if (k < 0) {
            const char *t = lookup(c);
            if (t) { add = t; add_len = strlen(t); }
        }
        if (n + add_len >= cap) break;
        memcpy(out + n, add, add_len);
        n += add_len;
        s += len;
    }
    out[n] = 0;
    return n;
}

mp_find *mp_find_new(void) { return calloc(1, sizeof(mp_find)); }

void mp_find_free(mp_find *f)
{
    if (!f) return;
    free(f->text);
    free(f->at);
    free(f);
}

int mp_find_add(mp_find *f, const char *title, const char *artist, const char *album, const char *album_artist)
{
    const char *field[4] = { title, artist, album, album_artist };
    size_t need = 1, i;
    char *p;
    for (i = 0; i < 4; i++) need += field[i] ? 3 * strlen(field[i]) + 1 : 1;
    if (f->len + need > f->cap) {
        size_t cap = (f->len + need) * 2;
        if (!(p = realloc(f->text, cap))) return -1;
        f->text = p;
        f->cap = cap;
    }
    if (f->n == f->max) {
        int max = f->max ? f->max * 2 : 256;
        size_t *at = realloc(f->at, (size_t)max * sizeof *at);
        if (!at) return -1;
        f->at = at;
        f->max = max;
    }
    f->at[f->n] = f->len;
    p = f->text + f->len;
    for (i = 0; i < 4; i++) {
        if (i) *p++ = '\n';         /* a word of a query has no '\n': it cannot run from one field into the next */
        if (field[i]) p += mp_find_fold(field[i], p, 3 * strlen(field[i]) + 1);
    }
    *p++ = 0;
    f->len = (size_t)(p - f->text);
    return f->n++;
}

int mp_find_prepare(mp_find_query *q, const char *text)
{
    char *p = q->buf;
    q->n = 0;
    mp_find_fold(text, q->buf, sizeof q->buf);
    while (q->n < MP_FIND_WORDS) {
        while (*p == ' ') p++;
        if (!*p) break;
        q->word[q->n++] = p;
        while (*p && *p != ' ') p++;
        if (*p) *p++ = 0;
    }
    return q->n;
}

int mp_find_matches(const mp_find *f, int i, const mp_find_query *q)
{
    int w;
    if (!q->n || i < 0 || i >= f->n) return 0;
    for (w = 0; w < q->n; w++)
        if (!strstr(f->text + f->at[i], q->word[w])) return 0;
    return 1;
}
