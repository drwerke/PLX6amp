/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_lrc.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define MAX_DEPTH 32
#define MAX_STAMPS 64                    /* times in front of one line */
#define MAX_MS (100000LL * 1000)

typedef struct { long long ms; size_t at; int order; } entry;

typedef struct {
    entry *e;
    int n, cap;
    char *pool;
    size_t used, pcap;
    int failed;
} list;

/* ---- text ---- */

static size_t put_utf8(char *out, uint32_t c)
{
    if (c < 0x80) { out[0] = (char)c; return 1; }
    if (c < 0x800) { out[0] = (char)(0xC0 | c >> 6); out[1] = (char)(0x80 | (c & 63)); return 2; }
    if (c < 0x10000) {
        out[0] = (char)(0xE0 | c >> 12); out[1] = (char)(0x80 | (c >> 6 & 63)); out[2] = (char)(0x80 | (c & 63));
        return 3;
    }
    out[0] = (char)(0xF0 | c >> 18); out[1] = (char)(0x80 | (c >> 12 & 63));
    out[2] = (char)(0x80 | (c >> 6 & 63)); out[3] = (char)(0x80 | (c & 63));
    return 4;
}

/* length of the valid sequence at p, 0 if there is none */
static size_t utf8_len(const unsigned char *p, size_t n)
{
    size_t len, i;
    uint32_t c, min;
    if (p[0] < 0x80) return 1;
    if ((p[0] & 0xE0) == 0xC0) { len = 2; c = p[0] & 31; min = 0x80; }
    else if ((p[0] & 0xF0) == 0xE0) { len = 3; c = p[0] & 15; min = 0x800; }
    else if ((p[0] & 0xF8) == 0xF0) { len = 4; c = p[0] & 7; min = 0x10000; }
    else return 0;
    if (len > n) return 0;
    for (i = 1; i < len; i++) {
        if ((p[i] & 0xC0) != 0x80) return 0;
        c = c << 6 | (p[i] & 63);
    }
    return c < min || c > 0x10FFFF || (c >= 0xD800 && c < 0xE000) ? 0 : len;
}

/* copy as valid UTF-8. A stray byte is read as Latin-1, so that accents of files saved in the old Windows encoding
 * survive; what has no meaning there becomes U+FFFD. */
static char *clean(const unsigned char *p, size_t n, size_t *len)
{
    char *out = malloc(n * 3 + 1);
    size_t i = 0, o = 0;
    if (!out) return NULL;
    while (i < n) {
        size_t l = utf8_len(p + i, n - i);
        if (l) { memcpy(out + o, p + i, l); o += l; i += l; }
        else { o += put_utf8(out + o, p[i] >= 0xA0 ? p[i] : 0xFFFD); i++; }
    }
    out[o] = 0;
    *len = o;
    return out;
}

/* ---- the list ---- */

/* one line: control characters become spaces, outer spaces go away */
static void add(list *l, long long ms, const char *s, size_t n)
{
    size_t i, start;
    if (l->failed || l->n >= MP_LRC_MAX_LINES) return;
    while (n && ((unsigned char)*s <= ' ' || *s == 127)) { s++; n--; }
    while (n && ((unsigned char)s[n - 1] <= ' ' || s[n - 1] == 127)) n--;
    if (n > MP_LRC_MAX_TEXT) {
        n = MP_LRC_MAX_TEXT;
        while (n && ((unsigned char)s[n] & 0xC0) == 0x80) n--;
    }
    if (l->n == l->cap) {
        int cap = l->cap ? l->cap * 2 : 64;
        entry *e = realloc(l->e, (size_t)cap * sizeof *e);
        if (!e) { l->failed = 1; return; }
        l->e = e; l->cap = cap;
    }
    if (l->used + n + 1 > l->pcap) {
        size_t cap = l->pcap ? l->pcap : 4096;
        char *p;
        while (cap < l->used + n + 1) cap *= 2;
        p = realloc(l->pool, cap);
        if (!p) { l->failed = 1; return; }
        l->pool = p; l->pcap = cap;
    }
    start = l->used;
    for (i = 0; i < n; i++) l->pool[l->used++] = (unsigned char)s[i] < ' ' || s[i] == 127 ? ' ' : s[i];
    l->pool[l->used++] = 0;
    l->e[l->n].ms = ms;
    l->e[l->n].at = start;
    l->e[l->n].order = l->n;
    l->n++;
}

/* ---- LRC and plain text ---- */

static int digits(const char **p, const char *end, int max, long long *v)
{
    int n = 0;
    *v = 0;
    while (*p < end && n < max && **p >= '0' && **p <= '9') { *v = *v * 10 + (**p - '0'); (*p)++; n++; }
    return n;
}

/* "mm:ss", "mm:ss.x", ".xx", ".xxx" (also ':' before the fraction), up to the closing character */
static int stamp(const char **p, const char *end, char close, long long *ms)
{
    const char *s = *p;
    long long m, sec, frac = 0;
    int n;
    if (!digits(&s, end, 4, &m) || s >= end || *s++ != ':' || !digits(&s, end, 2, &sec) || sec > 59) return 0;
    if (s < end && (*s == '.' || *s == ':')) {
        s++;
        if (!(n = digits(&s, end, 3, &frac))) return 0;
        for (; n < 3; n++) frac *= 10;
    }
    if (s >= end || *s != close) return 0;
    *p = s + 1;
    *ms = (m * 60 + sec) * 1000 + frac;
    return 1;
}

/* "[ar:...]" and the like: 1 if the line is only that; offset is read */
static int tag(const char *s, const char *end, long long *offset)
{
    static const char *const names[] = { "ar", "ti", "al", "au", "by", "offset", "re", "ve", "length", "la" };
    const char *colon;
    size_t i, k;
    if (end - s < 3 || *s != '[' || end[-1] != ']') return 0;
    s++; end--;
    colon = memchr(s, ':', (size_t)(end - s));
    if (!colon) return 0;
    for (i = 0; i < sizeof names / sizeof *names; i++) {
        for (k = 0; names[i][k] && s + k < colon && (s[k] | 32) == names[i][k]; k++) { }
        if (!names[i][k] && s + k == colon) break;
    }
    if (i == sizeof names / sizeof *names) return 0;
    if (i == 5) {
        const char *v = colon + 1;
        long long x;
        int neg;
        while (v < end && *v == ' ') v++;
        neg = v < end && *v == '-';
        if (v < end && (*v == '-' || *v == '+')) v++;
        if (digits(&v, end, 8, &x)) *offset = neg ? -x : x;
    }
    return 1;
}

/* removes the word times "<mm:ss.xx>" of the enhanced format, in place */
static size_t strip_words(char *s, size_t n)
{
    size_t i = 0, o = 0;
    while (i < n) {
        if (s[i] == '<') {
            const char *p = s + i + 1;
            long long ms;
            if (stamp(&p, s + n, '>', &ms)) { i = (size_t)(p - s); continue; }
        }
        s[o++] = s[i++];
    }
    return o;
}

static int parse_text(list *l, char *text, size_t len)
{
    char *p = text, *end = text + len;
    long long offset = 0;
    int timed = 0, pass, i;
    /* first find out whether any line has a time: the two kinds keep different lines */
    for (pass = 0; pass < 2; pass++) {
        for (p = text; p < end; ) {
            char *eol = p, *next, *s = p, *e;
            long long at[MAX_STAMPS], ms;
            const char *q;
            int n = 0;
            while (eol < end && *eol != '\n' && *eol != '\r') eol++;
            next = eol < end && *eol == '\r' && eol + 1 < end && eol[1] == '\n' ? eol + 2 : eol + 1;
            e = eol;
            while (s < e && (*s == ' ' || *s == '\t')) s++;
            while (e > s && (e[-1] == ' ' || e[-1] == '\t')) e--;
            while (s < e && *s == '[') {
                q = s + 1;
                if (!stamp(&q, e, ']', &ms)) break;
                if (n < MAX_STAMPS) at[n++] = ms;
                s = (char *)q;
                while (s < e && (*s == ' ' || *s == '\t')) s++;
            }
            if (!pass) {
                if (n) timed = 1;
                else tag(s, e, &offset);
            } else if (timed) {
                if (n) {
                    size_t tl = strip_words(s, (size_t)(e - s));
                    for (i = 0; i < n; i++) add(l, at[i], s, tl);
                }
            } else {
                long long dummy = 0;
                if (!tag(s, e, &dummy)) add(l, 0, s, (size_t)(e - s));
            }
            p = next;
        }
    }
    if (timed)
        for (i = 0; i < l->n; i++) {
            long long ms = l->e[i].ms - offset;       /* a positive offset shows the words earlier */
            l->e[i].ms = ms < 0 ? 0 : ms;
        }
    return timed;
}

/* ---- Line/Span, common part ---- */

typedef struct {
    char text[MP_LRC_MAX_TEXT + 8];
    size_t n;
    long long ms;                        /* -1 = none */
    int open;
} span_line;

static void span_text(span_line *s, const char *t, size_t n)
{
    size_t room = sizeof s->text - s->n;
    if (n > room) n = room;              /* add() cuts between characters */
    memcpy(s->text + s->n, t, n);
    s->n += n;
}

static void span_time(span_line *s, const char *v, size_t n)
{
    const char *p = v;
    long long ms;
    if (s->ms < 0 && digits(&p, v + n, 10, &ms) && ms < MAX_MS) s->ms = ms;
}

static void span_start(span_line *s) { s->n = 0; s->ms = -1; s->open = 1; }

static void span_end(list *l, span_line *s, int *timed)
{
    if (!s->open) return;
    if (s->ms >= 0) *timed = 1;
    add(l, s->ms, s->text, s->n);
    s->open = 0;
}

/* lines without a time are dropped from timed lyrics; in the others all times are 0 */
static void span_fix(list *l, int timed)
{
    int i, o = 0;
    for (i = 0; i < l->n; i++) {
        if (timed && l->e[i].ms < 0) continue;
        l->e[o] = l->e[i];
        if (!timed) l->e[o].ms = 0;
        l->e[o].order = o;
        o++;
    }
    l->n = o;
}

/* ---- XML ---- */

/* decodes entities in place; returns the new length */
static size_t unescape(char *s, size_t n)
{
    static const char *const name[] = { "amp;", "lt;", "gt;", "quot;", "apos;" };
    static const char value[] = "&<>\"'";
    size_t i = 0, o = 0, k;
    while (i < n) {
        if (s[i] == '&') {
            for (k = 0; k < 5; k++) {
                size_t len = strlen(name[k]);
                if (n - i - 1 >= len && !memcmp(s + i + 1, name[k], len)) break;
            }
            if (k < 5) { s[o++] = value[k]; i += 1 + strlen(name[k]); continue; }
            if (i + 2 < n && s[i + 1] == '#') {
                size_t j = i + 2;
                uint32_t c = 0, base = 10;
                int any = 0;
                if (s[j] == 'x') { base = 16; j++; }
                while (j < n && c <= 0x10FFFF) {
                    char d = s[j];
                    uint32_t v = d >= '0' && d <= '9' ? (uint32_t)(d - '0') : (d | 32) >= 'a' && (d | 32) <= 'f' ? (uint32_t)((d | 32) - 'a' + 10) : 99;
                    if (v >= base) break;
                    c = c * base + v; j++; any = 1;
                }
                /* "&#N;" is never shorter than the character it stands for */
                if (any && j < n && s[j] == ';' && c && c <= 0x10FFFF && !(c >= 0xD800 && c < 0xE000)) {
                    o += put_utf8(s + o, c);
                    i = j + 1;
                    continue;
                }
            }
        }
        s[o++] = s[i++];
    }
    return o;
}

static int xml_space(char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r'; }

static int parse_xml(list *l, char *p, size_t len)
{
    char *end = p + len;
    span_line cur;
    int timed = 0;
    cur.open = 0;
    while (p < end && (p = memchr(p, '<', (size_t)(end - p)))) {
        char *name = ++p;
        int closing, span, line;
        size_t nl;
        closing = p < end && *p == '/';
        if (closing) name = ++p;
        while (p < end && !xml_space(*p) && *p != '>' && *p != '/') p++;
        nl = (size_t)(p - name);
        line = nl == 4 && !memcmp(name, "Line", 4);
        span = nl == 4 && !memcmp(name, "Span", 4);
        if (line && closing) span_end(l, &cur, &timed);
        else if (line) { span_end(l, &cur, &timed); span_start(&cur); }
        /* attributes: also walked for other elements, so that a '<' or '>' inside a value is not taken for markup */
        while (p < end && *p != '>') {
            char *a, *v, quote;
            size_t al, vl;
            if (xml_space(*p) || *p == '/' || *p == '?') { p++; continue; }
            a = p;
            while (p < end && *p != '=' && *p != '>' && !xml_space(*p)) p++;
            al = (size_t)(p - a);
            while (p < end && xml_space(*p)) p++;
            if (p >= end || *p != '=') continue;
            p++;
            while (p < end && xml_space(*p)) p++;
            if (p >= end || (*p != '"' && *p != '\'')) continue;
            quote = *p++;
            v = p;
            while (p < end && *p != quote) p++;
            if (p >= end) break;
            vl = (size_t)(p - v);
            p++;
            if (!cur.open || !(line || span)) continue;
            if (span && al == 4 && !memcmp(a, "text", 4)) span_text(&cur, v, unescape(v, vl));
            else if (al == 11 && !memcmp(a, "startOffset", 11)) span_time(&cur, v, vl);
        }
        if (line && !closing && p < end && p[-1] == '/') span_end(l, &cur, &timed);
    }
    span_end(l, &cur, &timed);
    span_fix(l, timed);
    return timed;
}

/* ---- JSON ---- */

typedef struct {
    char *p, *end;
    list *l;
    span_line cur;
    int timed, bad;
} json;

static void j_space(json *j) { while (j->p < j->end && xml_space(*j->p)) j->p++; }

static int hex4(const char *p, uint32_t *c)
{
    int i;
    *c = 0;
    for (i = 0; i < 4; i++) {
        char d = p[i];
        if (d >= '0' && d <= '9') *c = *c * 16 + (uint32_t)(d - '0');
        else if ((d | 32) >= 'a' && (d | 32) <= 'f') *c = *c * 16 + (uint32_t)((d | 32) - 'a' + 10);
        else return 0;
    }
    return 1;
}

/* the string at p, decoded in place */
static char *j_string(json *j, size_t *len)
{
    char *s, *o;
    j_space(j);
    if (j->p >= j->end || *j->p != '"') { j->bad = 1; return NULL; }
    s = o = ++j->p;
    while (j->p < j->end && *j->p != '"') {
        char c = *j->p++;
        uint32_t u, low;
        if (c != '\\') { *o++ = c; continue; }
        if (j->p >= j->end) break;
        c = *j->p++;
        if (c == 'u') {
            if (j->end - j->p < 4 || !hex4(j->p, &u)) { j->bad = 1; return NULL; }
            j->p += 4;
            if (u >= 0xD800 && u < 0xDC00 && j->end - j->p >= 6 && j->p[0] == '\\' && j->p[1] == 'u' && hex4(j->p + 2, &low)
                && low >= 0xDC00 && low < 0xE000) {
                u = 0x10000 + ((u - 0xD800) << 10) + (low - 0xDC00);
                j->p += 6;
            }
            if ((u >= 0xD800 && u < 0xE000) || !u) u = 0xFFFD;
            o += put_utf8(o, u);
        } else *o++ = c == 'n' || c == 't' || c == 'r' || c == 'b' || c == 'f' ? ' ' : c;
    }
    if (j->p >= j->end) { j->bad = 1; return NULL; }
    j->p++;
    *len = (size_t)(o - s);
    return s;
}

enum { K_OTHER, K_LINE, K_TEXT, K_TIME };

static void j_value(json *j, int depth, int key)
{
    char c;
    j_space(j);
    if (depth > MAX_DEPTH || j->p >= j->end || j->l->failed) { j->bad = 1; return; }
    c = *j->p;
    if (c == '{' || c == '[') {
        char close = c == '{' ? '}' : ']';
        /* an object which is the value of "Line", or an element of that array, is one line */
        int is_line = c == '{' && key == K_LINE && !j->cur.open;
        if (is_line) span_start(&j->cur);
        j->p++;
        while (!j->bad) {
            int k = c == '[' ? key : K_OTHER;
            j_space(j);
            if (j->p < j->end && *j->p == close) { j->p++; break; }
            if (c == '{') {
                size_t n;
                char *name = j_string(j, &n);
                if (!name) break;
                if (n == 4 && !memcmp(name, "Line", 4)) k = K_LINE;
                else if (n == 4 && !memcmp(name, "text", 4)) k = K_TEXT;
                else if (n == 11 && !memcmp(name, "startOffset", 11)) k = K_TIME;
                j_space(j);
                if (j->p >= j->end || *j->p != ':') { j->bad = 1; break; }
                j->p++;
            }
            j_value(j, depth + 1, k);
            j_space(j);
            if (j->p < j->end && *j->p == ',') j->p++;
            else if (j->p >= j->end || *j->p != close) j->bad = 1;
        }
        if (is_line) span_end(j->l, &j->cur, &j->timed);
    } else if (c == '"') {
        size_t n;
        char *s = j_string(j, &n);
        if (!s || !j->cur.open) return;
        if (key == K_TEXT) span_text(&j->cur, s, n);
        else if (key == K_TIME) span_time(&j->cur, s, n);
    } else {
        char *s = j->p;
        while (j->p < j->end && !xml_space(*j->p) && *j->p != ',' && *j->p != '}' && *j->p != ']') j->p++;
        if (j->p == s) j->bad = 1;
        else if (key == K_TIME && j->cur.open) span_time(&j->cur, s, (size_t)(j->p - s));
    }
}

static int parse_json(list *l, char *p, size_t len)
{
    json j;
    memset(&j, 0, sizeof j);
    j.p = p; j.end = p + len; j.l = l;
    j_value(&j, 0, K_OTHER);
    if (j.bad) l->n = 0;                 /* half an answer is not shown */
    span_fix(l, j.timed);
    return j.timed;
}

/* ---- */

static int by_time(const void *a, const void *b)
{
    const entry *x = a, *y = b;
    if (x->ms != y->ms) return x->ms < y->ms ? -1 : 1;
    return x->order - y->order;
}

static int starts(const char *s, const char *prefix) { return !strncmp(s, prefix, strlen(prefix)); }

mp_lrc *mp_lrc_parse(const void *data, size_t len)
{
    list l;
    mp_lrc *r = NULL;
    char *text, *p;
    size_t n;
    int timed, first = 0, i;
    if (!data || !len || len > MP_LRC_MAX_BYTES || memchr(data, 0, len)) return NULL;
    if (len >= 3 && !memcmp(data, "\xEF\xBB\xBF", 3)) { data = (const char *)data + 3; len -= 3; }
    if (!(text = clean(data, len, &n))) return NULL;
    memset(&l, 0, sizeof l);
    for (p = text; xml_space(*p); p++) { }
    if (*p == '{') timed = parse_json(&l, p, n - (size_t)(p - text));
    else if (starts(p, "<?xml") || starts(p, "<MediaContainer") || starts(p, "<Lyrics") || starts(p, "<Line"))
        timed = parse_xml(&l, p, n - (size_t)(p - text));
    else if (starts(p, "<!DOCTYPE") || starts(p, "<html")) timed = 0;          /* an error page */
    else timed = parse_text(&l, text, n);
    free(text);
    if (timed && l.n) qsort(l.e, (size_t)l.n, sizeof *l.e, by_time);
    else
        while (first < l.n && !l.pool[l.e[first].at]) first++;                  /* empty lines around plain text */
    if (!timed) while (l.n > first && !l.pool[l.e[l.n - 1].at]) l.n--;
    /* lyrics made of pauses only are no lyrics */
    for (i = first; i < l.n && !l.pool[l.e[i].at]; i++) { }
    if (l.failed || i >= l.n || !(r = calloc(1, sizeof *r)) || !(r->line = malloc((size_t)(l.n - first) * sizeof *r->line))) {
        free(r);
        free(l.e);
        free(l.pool);
        return NULL;
    }
    r->n = l.n - first;
    r->timed = timed;
    r->pool = l.pool;
    for (i = 0; i < r->n; i++) {
        r->line[i].ms = l.e[first + i].ms;
        r->line[i].text = l.pool + l.e[first + i].at;
    }
    free(l.e);
    return r;
}

void mp_lrc_free(mp_lrc *l)
{
    if (!l) return;
    free(l->line);
    free(l->pool);
    free(l);
}

int mp_lrc_at(const mp_lrc *l, long long ms)
{
    int lo = 0, hi;
    if (!l || !l->timed) return -1;
    hi = l->n;                           /* first line later than ms */
    while (lo < hi) {
        int mid = lo + (hi - lo) / 2;
        if (l->line[mid].ms <= ms) lo = mid + 1;
        else hi = mid;
    }
    return lo - 1;
}
