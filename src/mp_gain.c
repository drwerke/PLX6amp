/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_gain.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define ONE_Q24 (1 << 24)
#define RAMP_FRAMES 22050               /* 0.5 s: change of setting, or data that arrived late */

/* ---- tags ---- */

/* locale independent: [+-]digits[.|,digits], optionally followed by "dB". 0 = not a number */
static int number(const char *s, size_t n, double *out)
{
    size_t i = 0;
    int neg = 0, digits = 0;
    double v = 0, scale = 1;
    while (i < n && (s[i] == ' ' || s[i] == '\t')) i++;
    if (i < n && (s[i] == '+' || s[i] == '-')) neg = s[i++] == '-';
    for (; i < n && s[i] >= '0' && s[i] <= '9' && digits < 12; i++, digits++) v = v * 10 + (s[i] - '0');
    if (i < n && (s[i] == '.' || s[i] == ','))
        for (i++; i < n && s[i] >= '0' && s[i] <= '9'; i++, digits++)
            if (scale < 1e9) { v = v * 10 + (s[i] - '0'); scale *= 10; }
    if (!digits) return 0;
    while (i < n && (s[i] == ' ' || s[i] == '\t')) i++;
    if (i + 1 < n && (s[i] | 32) == 'd' && (s[i + 1] | 32) == 'b') i += 2;
    while (i < n && (s[i] == ' ' || s[i] == '\t' || !s[i] || s[i] == '\r' || s[i] == '\n')) i++;
    if (i != n) return 0;
    *out = (neg ? -v : v) / scale;
    return 1;
}

void mp_rg_value(mp_rg *rg, unsigned what, const char *s, size_t n)
{
    double v;
    if (!s || !number(s, n, &v)) return;
    if (what == MP_RG_TRACK_GAIN || what == MP_RG_ALBUM_GAIN) {
        if (v < -60 || v > 60) return;
        *(what == MP_RG_TRACK_GAIN ? &rg->track_mdb : &rg->album_mdb) = (int32_t)lround(v * 1000);
    } else if (what == MP_RG_TRACK_PEAK || what == MP_RG_ALBUM_PEAK) {
        if (v <= 0 || v > 16) return;
        *(what == MP_RG_TRACK_PEAK ? &rg->track_peak : &rg->album_peak) = (float)v;
    } else return;
    rg->have |= what;
}

static int same_name(const char *s, const char *name, size_t n)     /* name in upper case */
{
    size_t i;
    for (i = 0; i < n; i++) {
        char c = s[i] >= 'a' && s[i] <= 'z' ? (char)(s[i] - 32) : s[i];
        if (c != name[i]) return 0;
    }
    return 1;
}

void mp_rg_comment(mp_rg *rg, const char *s, size_t n)
{
    static const char *const names[] = { "REPLAYGAIN_TRACK_GAIN", "REPLAYGAIN_TRACK_PEAK", "REPLAYGAIN_ALBUM_GAIN",
                                         "REPLAYGAIN_ALBUM_PEAK" };
    int k;
    for (k = 0; k < 4; k++) {
        size_t len = strlen(names[k]);
        if (n > len && s[len] == '=' && same_name(s, names[k], len)) {
            mp_rg_value(rg, 1u << k, s + len + 1, n - len - 1);
            return;
        }
    }
}

void mp_rg_merge(mp_rg *d, const mp_rg *s)
{
    unsigned add = s->have & ~d->have;
    if (add & MP_RG_TRACK_GAIN) d->track_mdb = s->track_mdb;
    if (add & MP_RG_TRACK_PEAK) d->track_peak = s->track_peak;
    if (add & MP_RG_ALBUM_GAIN) d->album_mdb = s->album_mdb;
    if (add & MP_RG_ALBUM_PEAK) d->album_peak = s->album_peak;
    d->have |= add;
}

/* ---- FLAC header read on its own ---- */

static uint32_t le32(const uint8_t *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }

static void vorbis_block(const uint8_t *p, size_t n, mp_rg *rg)
{
    size_t off;
    uint32_t count, i, len;
    if (n < 8) return;
    len = le32(p);
    if (len > n - 8) return;
    off = 4 + (size_t)len;
    count = le32(p + off);
    off += 4;
    for (i = 0; i < count && n - off >= 4; i++) {
        len = le32(p + off);
        off += 4;
        if (len > n - off) return;
        mp_rg_comment(rg, (const char *)p + off, len);
        off += len;
    }
}

int mp_rg_flac_head(const uint8_t *buf, size_t n, long long base, mp_rg *rg, long long *next)
{
    size_t off = 0;
    *next = 0;
    if (!base) {
        if (n >= 10 && !memcmp(buf, "ID3", 3)) {
            off = 10 + ((size_t)(buf[6] & 127) << 21 | (buf[7] & 127) << 14 | (buf[8] & 127) << 7 | (buf[9] & 127));
            if (off > n || n - off < 4) return 1;
        }
        if (n - off < 4 || memcmp(buf + off, "fLaC", 4)) return 1;
        off += 4;
    }
    for (;;) {
        uint32_t len;
        int type, last;
        if (off > n || n - off < 4) break;
        last = buf[off] >> 7;
        type = buf[off] & 127;
        len = (uint32_t)buf[off + 1] << 16 | buf[off + 2] << 8 | buf[off + 3];
        if (type == 127) return 1;
        if (type == 4) {
            if (len <= n - off - 4) { vorbis_block(buf + off + 4, len, rg); return 1; }
            if (!off) {                         /* larger than a whole window: use what is there */
                vorbis_block(buf + off + 4, n - off - 4, rg);
                return 1;
            }
            break;
        }
        if (last) return 1;
        off += 4 + (size_t)len;
    }
    if (!off) return 1;
    *next = base + (long long)off;
    return 0;
}

void mp_rg_fetch(const mp_net_cfg *cfg, const char *url, const char *headers, int *cancel, mp_rg *rg)
{
    mp_net_cfg c = *cfg;
    uint8_t *buf = malloc(MP_RG_HEAD);
    char hdr[2048];
    long long from = 0;
    int i;
    if (c.timeout_ms > 4000) c.timeout_ms = 4000;       /* the track matters more than its volume */
    for (i = 0; buf && i < 2; i++) {
        mp_netinfo info;
        mp_http *h;
        size_t got = 0;
        long r = 0;
        int done;
        snprintf(hdr, sizeof hdr, "%sRange: bytes=%lld-%lld\r\n", headers ? headers : "", from, from + MP_RG_HEAD - 1);
        h = mp_http_open(&c, "GET", url, hdr, NULL, 0, cancel, &info);
        if (!h) break;
        /* a server ignoring Range answers 200: still only MP_RG_HEAD bytes are read */
        if (info.status == 206 || (info.status == 200 && !from))
            while (got < MP_RG_HEAD && (r = mp_http_read(h, (char *)buf + got, MP_RG_HEAD - got)) > 0) got += (size_t)r;
        mp_http_close(h);
        if (!got) break;
        done = mp_rg_flac_head(buf, got, from, rg, &from);
        if (done) break;
    }
    free(buf);
}

/* ---- ID3v2 and LAME tag ---- */

enum { S_HEAD, S_EXT, S_FRAME_HEAD, S_BODY, S_SKIP, S_MPEG, S_DONE };
#define MPEG_NEED 200

void mp_rgscan_init(mp_rgscan *s)
{
    memset(s, 0, sizeof *s);
    s->need = 10;
}

static uint32_t syncsafe(const uint8_t *p) { return (uint32_t)(p[0] & 127) << 21 | (p[1] & 127) << 14 | (p[2] & 127) << 7 | (p[3] & 127); }
static uint32_t be32(const uint8_t *p) { return (uint32_t)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]; }

static void expect(mp_rgscan *s, int state, uint32_t need) { s->state = state; s->need = need; s->have = 0; }

static void next_frame(mp_rgscan *s)
{
    if (s->left >= 10) expect(s, S_FRAME_HEAD, 10);
    else if (s->left) { s->skip = s->left; s->left = 0; s->state = S_SKIP; s->after = S_MPEG; }
    else expect(s, S_MPEG, MPEG_NEED);
}

/* TXXX body: encoding, description, NUL, value. UTF-16 is reduced to its ASCII bytes, which is all these tags use. */
static void txxx(mp_rg *rg, const uint8_t *p, size_t n)
{
    char text[512];
    size_t i = 1, k = 0, desc = 0;
    int wide;
    if (n < 2) return;
    wide = p[0] == 1 || p[0] == 2;
    for (; i < n && k < sizeof text - 1; i += wide ? 2 : 1) {
        unsigned c = p[i];
        if (wide) {
            unsigned d = i + 1 < n ? p[i + 1] : 0;
            if ((c == 0xff && d == 0xfe) || (c == 0xfe && d == 0xff)) continue;       /* byte order mark */
            if (!c) c = d;                                                            /* big endian */
        }
        if (!c) {
            if (desc) break;
            desc = k;
            text[k++] = '=';
        } else text[k++] = (char)c;
    }
    if (desc) mp_rg_comment(rg, text, k);
}

static void lame_gain(mp_rg *rg, const uint8_t *p)
{
    unsigned v = (unsigned)p[0] << 8 | p[1], name = v >> 13, origin = (v >> 10) & 7;
    int32_t mdb = (int32_t)(v & 511) * 100;
    unsigned what = name == 1 ? MP_RG_TRACK_GAIN : name == 2 ? MP_RG_ALBUM_GAIN : 0;
    if (!what || !origin || (rg->have & what)) return;              /* ID3 text tags come first and win */
    if (v & 512) mdb = -mdb;
    *(what == MP_RG_TRACK_GAIN ? &rg->track_mdb : &rg->album_mdb) = mdb;
    rg->have |= what;
}

/* first MPEG layer III frame: "Xing"/"Info" header followed by the LAME extension */
static void lame_tag(mp_rg *rg, const uint8_t *p, size_t n)
{
    size_t off;
    uint32_t flags, peak;
    int v1, mono;
    if (n < 4 || p[0] != 0xff || (p[1] & 0xe0) != 0xe0 || ((p[1] >> 1) & 3) != 1) return;
    v1 = ((p[1] >> 3) & 3) == 3;
    mono = (p[3] >> 6) == 3;
    off = 4 + (v1 ? (mono ? 17 : 32) : (mono ? 9 : 17));
    if (off + 8 > n || (memcmp(p + off, "Xing", 4) && memcmp(p + off, "Info", 4))) return;
    flags = be32(p + off + 4);
    off += 8 + (flags & 1 ? 4 : 0) + (flags & 2 ? 4 : 0) + (flags & 4 ? 100 : 0) + (flags & 8 ? 4 : 0);
    if (off + 19 > n || memcmp(p + off, "LAME", 4)) return;
    peak = be32(p + off + 11);
    lame_gain(rg, p + off + 15);
    lame_gain(rg, p + off + 17);
    /* the peak is fixed point 9.23; values outside a plausible range (old float format, unset) are ignored */
    if ((rg->have & MP_RG_TRACK_GAIN) && !(rg->have & MP_RG_TRACK_PEAK) && peak > (1u << 19) && peak < (1u << 25)) {
        rg->track_peak = (float)peak / (float)(1u << 23);
        rg->have |= MP_RG_TRACK_PEAK;
    }
}

static void consume(mp_rgscan *s)
{
    const uint8_t *b = s->buf;
    if (s->state == S_HEAD) {
        if (!memcmp(b, "ID3", 3)) {
            s->ver = b[3];
            s->left = syncsafe(b + 6);
            if ((s->ver != 3 && s->ver != 4) || (b[5] & 0x80)) {        /* v2.2 and unsynchronised tags: skipped */
                s->skip = s->left; s->left = 0; s->state = S_SKIP; s->after = S_MPEG;
            } else if ((b[5] & 0x40) && s->left >= 4) expect(s, S_EXT, 4);
            else next_frame(s);
        } else {                                        /* no ID3 tag: these bytes start the first frame */
            s->state = S_MPEG; s->need = MPEG_NEED;
        }
    } else if (s->state == S_EXT) {
        uint32_t n = s->ver == 4 ? syncsafe(b) : be32(b) + 4;
        s->left -= 4;
        s->skip = n > 4 ? n - 4 : 0;
        if (s->skip > s->left) s->skip = s->left;
        s->left -= s->skip;
        s->state = S_SKIP; s->after = S_FRAME_HEAD;
    } else if (s->state == S_FRAME_HEAD) {
        uint32_t n = s->ver == 4 ? syncsafe(b + 4) : be32(b + 4);
        s->left -= 10;
        if (!b[0] || n > s->left) {                     /* padding, or a broken size: skip the rest of the tag */
            s->skip = s->left; s->left = 0; s->state = S_SKIP; s->after = S_MPEG;
            return;
        }
        s->left -= n;
        if (!memcmp(b, "TXXX", 4) && n && n <= sizeof s->buf) expect(s, S_BODY, n);
        else { s->skip = n; s->state = S_SKIP; s->after = S_FRAME_HEAD; }
    } else if (s->state == S_BODY) {
        txxx(&s->rg, b, s->need);
        next_frame(s);
    } else if (s->state == S_MPEG) {
        lame_tag(&s->rg, b, s->need);
        s->state = S_DONE;
    }
}

void mp_rgscan_push(mp_rgscan *s, const void *data, size_t n)
{
    const uint8_t *p = data;
    while (s->state != S_DONE) {
        if (s->state == S_SKIP) {
            size_t k = s->skip < n ? s->skip : n;
            s->skip -= (uint32_t)k; p += k; n -= k;
            if (s->skip) return;
            if (s->after == S_FRAME_HEAD) next_frame(s);
            else expect(s, S_MPEG, MPEG_NEED);
        } else {
            size_t k = s->need - s->have < n ? s->need - s->have : n;
            memcpy(s->buf + s->have, p, k);
            s->have += (uint32_t)k; p += k; n -= k;
            if (s->have < s->need) return;
            consume(s);
        }
    }
}

/* ---- choice of the gain ---- */

int32_t mp_gain_target(const mp_gain_cfg *c, const mp_rg *rg, int in_album)
{
    int album, known, have_peak;
    int32_t mdb, q;
    double peak = 0;
    if (c->mode == MP_GAIN_OFF) return MP_GAIN_UNITY;
    album = c->mode == MP_GAIN_ALBUM || (c->mode == MP_GAIN_AUTO && in_album);
    if (album && !(rg->have & MP_RG_ALBUM_GAIN)) album = 0;
    else if (!album && !(rg->have & MP_RG_TRACK_GAIN) && (rg->have & MP_RG_ALBUM_GAIN)) album = 1;
    known = !!(rg->have & (album ? MP_RG_ALBUM_GAIN : MP_RG_TRACK_GAIN));
    mdb = known ? (album ? rg->album_mdb : rg->track_mdb) : c->neutral ? 0 : c->untagged_mdb;
    mdb += c->preamp_mdb;
    if (mdb > 24000) mdb = 24000;
    if (mdb < -60000) mdb = -60000;
    q = (int32_t)lround(MP_GAIN_UNITY * pow(10.0, mdb / 20000.0));
    if (q > 0xffff) q = 0xffff;
    have_peak = !!(rg->have & (album ? MP_RG_ALBUM_PEAK : MP_RG_TRACK_PEAK));
    if (have_peak) peak = album ? rg->album_peak : rg->track_peak;
    if (have_peak && known) {
        int32_t top = (int32_t)(MP_GAIN_UNITY / peak);             /* rounded down: the peak cannot clip */
        if (q > top) q = top;
    } else if (q > MP_GAIN_UNITY) q |= MP_GAIN_LIMIT;
    return q;
}

int mp_gain_in_album(int shuffle, const char *album, int index, const char *prev, int prev_index,
                     const char *next, int next_index)
{
    if (shuffle || !album || !*album) return 0;
    if (prev && !strcmp(prev, album) && (!index || !prev_index || prev_index == index - 1)) return 1;
    return next && !strcmp(next, album) && (!index || !next_index || next_index == index + 1);
}

/* ---- producer and control ---- */

void mp_gain_init(mp_gain *g)
{
    memset(g, 0, sizeof *g);
    g->fade = ONE_Q24;
    mp_gain_reset(g);
}

void mp_gain_reset(mp_gain *g)
{
    g->count = g->cur = 0;
    g->level = g->goal = MP_GAIN_UNITY << 12;
    g->step = 0;
    g->limit = 0;
    g->slept = 0;
}

int mp_gain_add(mp_gain *g, uint32_t pos, int32_t target, int newtrack)
{
    uint32_t n = g->count, cur = __atomic_load_n(&g->cur, __ATOMIC_ACQUIRE), k = n % MP_GAIN_SEGS;
    if (n - cur >= MP_GAIN_SEGS - 1) return 0;          /* the slot of the current segment stays */
    __atomic_store_n(&g->seg[k].pos, pos, __ATOMIC_RELAXED);
    __atomic_store_n(&g->seg[k].target, target, __ATOMIC_RELAXED);
    __atomic_store_n(&g->seg[k].newtrack, newtrack, __ATOMIC_RELAXED);
    __atomic_store_n(&g->count, n + 1, __ATOMIC_RELEASE);
    return 1;
}

void mp_gain_set(mp_gain *g, uint32_t index, int32_t target)
{
    __atomic_store_n(&g->seg[index % MP_GAIN_SEGS].target, target, __ATOMIC_RELAXED);
}

void mp_gain_truncate(mp_gain *g, uint32_t pos)
{
    uint32_t n = g->count, cur = __atomic_load_n(&g->cur, __ATOMIC_ACQUIRE);
    while (n != cur && (int32_t)(g->seg[(n - 1) % MP_GAIN_SEGS].pos - pos) >= 0) n--;
    __atomic_store_n(&g->count, n, __ATOMIC_RELEASE);
}

void mp_gain_fade(mp_gain *g, int32_t frames)
{
    __atomic_store_n(&g->fade_frames, frames, __ATOMIC_RELAXED);
    __atomic_fetch_add(&g->fade_serial, 1, __ATOMIC_RELEASE);
}

/* ---- callback: no locks, allocations or library calls ---- */

uint32_t mp_gain_limit(mp_gain *g, uint32_t tail, uint32_t want)
{
    uint32_t n, i;
    if (!__atomic_load_n(&g->stop_after, __ATOMIC_ACQUIRE)) return want;
    if (__atomic_load_n(&g->slept, __ATOMIC_RELAXED)) return 0;
    n = __atomic_load_n(&g->count, __ATOMIC_ACQUIRE);
    if (!g->cur) return want;                           /* nothing heard yet */
    for (i = g->cur; i != n && (int32_t)(n - i) > 0; i++) {
        uint32_t ahead;
        if (!__atomic_load_n(&g->seg[i % MP_GAIN_SEGS].newtrack, __ATOMIC_RELAXED)) continue;
        ahead = __atomic_load_n(&g->seg[i % MP_GAIN_SEGS].pos, __ATOMIC_RELAXED) - tail;
        if (ahead >= want) return want;
        if (!ahead) __atomic_store_n(&g->slept, 1, __ATOMIC_RELEASE);
        return ahead;
    }
    return want;
}

static void start_fade(mp_gain *g)
{
    uint32_t serial = __atomic_load_n(&g->fade_serial, __ATOMIC_ACQUIRE);
    int32_t frames;
    if (serial == g->fade_seen) return;
    g->fade_seen = serial;
    frames = __atomic_load_n(&g->fade_frames, __ATOMIC_RELAXED);
    if (frames > 0) g->fade_step = -(g->fade / frames + 1);
    else g->fade_step = ONE_Q24 / RAMP_FRAMES + 1;
}

/* one stretch belonging to one segment */
static void process(mp_gain *g, int16_t *s, uint32_t frames, int32_t target)
{
    int32_t goal = (target & 0xffff) << 12;
    uint32_t i;
    if (goal != g->goal) {
        g->goal = goal;
        g->step = (goal - g->level) / RAMP_FRAMES;
        if (!g->step) g->step = goal > g->level ? 1 : -1;
    }
    /* while going down from a boost the limiter stays on */
    g->limit = (target & MP_GAIN_LIMIT) || (g->limit && g->level > (MP_GAIN_UNITY << 12) && g->level != g->goal);
    /* unity and nothing moving: the samples are not touched */
    if (g->level == g->goal && g->level == (MP_GAIN_UNITY << 12) && g->fade == ONE_Q24 && !g->fade_step) return;
    for (i = 0; i < frames; i++) {
        int32_t gain, c;
        if (g->level != g->goal) {
            g->level += g->step;
            if ((g->step > 0 && g->level > g->goal) || (g->step < 0 && g->level < g->goal)) g->level = g->goal;
        }
        if (g->fade_step) {
            g->fade += g->fade_step;
            if (g->fade <= 0) { g->fade = 0; g->fade_step = 0; }
            else if (g->fade >= ONE_Q24) { g->fade = ONE_Q24; g->fade_step = 0; }
        }
        gain = g->level >> 12;
        for (c = 0; c < 2; c++) {
            int32_t v = ((int32_t)s[2 * i + c] * gain + 2048) >> 12;
            v = mp_gain_shape(v, g->limit);
            if (g->fade != ONE_Q24) v = (v * (g->fade >> 10)) >> 14;
            s[2 * i + c] = (int16_t)v;
        }
    }
}

void mp_gain_apply(mp_gain *g, int16_t *s, uint32_t n, uint32_t tail)
{
    uint32_t count = __atomic_load_n(&g->count, __ATOMIC_ACQUIRE);
    start_fade(g);
    while (n >= 2) {
        uint32_t cur = g->cur, chunk = n;
        int32_t target = MP_GAIN_UNITY;
        while (cur != count && (int32_t)(count - cur) > 0 &&
               (int32_t)(tail - __atomic_load_n(&g->seg[cur % MP_GAIN_SEGS].pos, __ATOMIC_RELAXED)) >= 0) {
            /* a new segment starts exactly here: no ramp */
            int32_t t = __atomic_load_n(&g->seg[cur % MP_GAIN_SEGS].target, __ATOMIC_RELAXED);
            g->level = g->goal = (t & 0xffff) << 12;
            g->limit = !!(t & MP_GAIN_LIMIT);
            cur++;
        }
        __atomic_store_n(&g->cur, cur, __ATOMIC_RELEASE);
        if (cur) target = __atomic_load_n(&g->seg[(cur - 1) % MP_GAIN_SEGS].target, __ATOMIC_RELAXED);
        if (cur != count && (int32_t)(count - cur) > 0) {
            uint32_t ahead = __atomic_load_n(&g->seg[cur % MP_GAIN_SEGS].pos, __ATOMIC_RELAXED) - tail;
            if (ahead < chunk) chunk = ahead;
        }
        chunk &= ~1u;
        if (!chunk) break;
        process(g, s, chunk / 2, target);
        s += chunk; tail += chunk; n -= chunk;
    }
}
