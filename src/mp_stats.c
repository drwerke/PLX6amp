// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#include "mp_stats.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define DAYS_KEPT 32768                 // about 90 years back from today
#define MONTHS_KEPT 720
#define MAX_STRING 300

typedef struct {
    char *key, *title, *sub, *thumb;    // one block: title, sub and thumb follow key
    int real;                           // key comes from the server
    long plays;
    long long last, ms;
} item;

typedef struct {
    item *items;
    long count, size;
    long *slot;                         // open addressing over items, index + 1
    long nslots;
} table;

struct mp_stats {
    long long now, since, oldest;
    int period, partial;
    long rows, max_rows, max_keys, days;
    long today;
    int year, month;                    // of today
    table t[MP_STATS_KINDS];
    uint64_t *seen;                     // hashes of the row identifiers
    long nseen, seen_size;
    unsigned char day_bit[DAYS_KEPT / 8];
    long per_day[31];                   // by days ago
    long per_month[MONTHS_KEPT];        // by months ago
};

static uint64_t hash(const char *a, const char *b)
{
    uint64_t h = 1469598103934665603ULL;
    for (; *a; a++) h = (h ^ (unsigned char)*a) * 1099511628211ULL;
    h = (h ^ 31) * 1099511628211ULL;
    for (; b && *b; b++) h = (h ^ (unsigned char)*b) * 1099511628211ULL;
    return h ? h : 1;
}

// days since 1970-01-01 of a civil date
static long civil(int y, int m, int d)
{
    y -= m <= 2;
    long era = (y >= 0 ? y : y - 399) / 400;
    long yoe = y - era * 400;
    long doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
    long doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + doe - 719468;
}

static void civil_from(long z, int *y, int *m, int *d)
{
    z += 719468;
    long era = (z >= 0 ? z : z - 146096) / 146097;
    long doe = z - era * 146097;
    long yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    long doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    long mp = (5 * doy + 2) / 153;
    *d = (int)(doy - (153 * mp + 2) / 5 + 1);
    *m = (int)(mp < 10 ? mp + 3 : mp - 9);
    *y = (int)(yoe + era * 400 + (*m <= 2));
}

static struct tm local(long long at)
{
    time_t t = (time_t)at;
    struct tm tm;
    memset(&tm, 0, sizeof tm);
    localtime_r(&t, &tm);
    return tm;
}

long mp_stats_day(long long at)
{
    struct tm tm = local(at);
    return civil(tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday);
}

long long mp_stats_since(long long now, int period)
{
    if (period >= MP_PERIOD_ALL) return 0;
    struct tm tm = local(now);
    if (period == MP_PERIOD_YEAR) { tm.tm_mday = 1; tm.tm_mon -= 11; }
    else tm.tm_mday -= period == MP_PERIOD_WEEK ? 6 : 29;
    tm.tm_hour = tm.tm_min = tm.tm_sec = 0;
    tm.tm_isdst = -1;                   // the offset of that day, not of today
    return (long long)mktime(&tm);
}

mp_stats *mp_stats_new(long long now, int period, long max_rows, long max_keys)
{
    mp_stats *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    s->now = now;
    s->period = period;
    s->since = mp_stats_since(now, period);
    s->max_rows = max_rows > 0 ? max_rows : 1;
    s->max_keys = max_keys > 0 ? max_keys : 1;
    struct tm tm = local(now);
    s->year = tm.tm_year + 1900;
    s->month = tm.tm_mon + 1;
    s->today = civil(s->year, s->month, tm.tm_mday);
    for (s->seen_size = 64; s->seen_size < 2 * s->max_rows; s->seen_size *= 2);
    s->seen = calloc(s->seen_size, sizeof *s->seen);
    if (!s->seen) { free(s); return NULL; }
    return s;
}

void mp_stats_free(mp_stats *s)
{
    if (!s) return;
    for (int k = 0; k < MP_STATS_KINDS; k++) {
        for (long i = 0; i < s->t[k].count; i++) free(s->t[k].items[i].key);
        free(s->t[k].items);
        free(s->t[k].slot);
    }
    free(s->seen);
    free(s);
}

// 1 = already there
static int seen_before(mp_stats *s, const char *id)
{
    uint64_t h = hash(id, NULL);
    long mask = s->seen_size - 1, i = (long)(h & mask);
    while (s->seen[i]) {
        if (s->seen[i] == h) return 1;
        i = (i + 1) & mask;
    }
    if (s->nseen < s->seen_size / 2 + 1) { s->seen[i] = h; s->nseen++; }
    return 0;
}

static size_t bounded(const char *a)
{
    size_t n = strlen(a);
    if (n <= MAX_STRING) return n;
    for (n = MAX_STRING; n && (a[n] & 0xC0) == 0x80; n--);       // not inside a UTF-8 character
    return n;
}

static int grow(table *t)
{
    if (t->count == t->size) {
        long size = t->size ? t->size * 2 : 64;
        item *items = realloc(t->items, size * sizeof *items);
        if (!items) return 0;
        t->items = items;
        t->size = size;
    }
    if (2 * (t->count + 1) > t->nslots) {
        long n = t->nslots ? t->nslots * 2 : 128;
        long *slot = calloc(n, sizeof *slot);
        if (!slot) return 0;
        for (long i = 0; i < t->count; i++) {
            long j = (long)(hash(t->items[i].key, t->items[i].real ? "k" : "n") & (n - 1));
            while (slot[j]) j = (j + 1) & (n - 1);
            slot[j] = i + 1;
        }
        free(t->slot);
        t->slot = slot;
        t->nslots = n;
    }
    return 1;
}

// the item of `key`, or of the names when there is no key; NULL if the table is full
static item *find(mp_stats *s, int kind, const char *key, const char *title, const char *sub, const char *thumb)
{
    table *t = &s->t[kind];
    char name[2 * MAX_STRING + 2];
    int real = key && *key;
    if (!real) {
        if (!title || !*title) return NULL;
        size_t a = bounded(title), b = sub ? bounded(sub) : 0;
        memcpy(name, title, a);
        name[a] = '\x1f';
        memcpy(name + a + 1, sub ? sub : "", b);
        name[a + 1 + b] = 0;
        key = name;
    }
    if (!grow(t)) { s->partial = 1; return NULL; }
    long mask = t->nslots - 1, j = (long)(hash(key, real ? "k" : "n") & mask);
    while (t->slot[j]) {
        item *it = &t->items[t->slot[j] - 1];
        if (it->real == real && !strcmp(it->key, key)) return it;
        j = (j + 1) & mask;
    }
    if (t->count >= s->max_keys) { s->partial = 1; return NULL; }
    const char *part[4] = { key, title ? title : "", sub ? sub : "", thumb ? thumb : "" };
    size_t len[4], total = 0;
    for (int i = 0; i < 4; i++) {
        len[i] = i ? bounded(part[i]) : strlen(part[i]);
        total += len[i] + 1;
    }
    char *block = malloc(total);
    if (!block) { s->partial = 1; return NULL; }
    item *it = &t->items[t->count];
    memset(it, 0, sizeof *it);
    char *p = block, **field[4] = { &it->key, &it->title, &it->sub, &it->thumb };
    for (int i = 0; i < 4; i++) {
        *field[i] = p;
        memcpy(p, part[i], len[i]);
        p[len[i]] = 0;
        p += len[i] + 1;
    }
    it->real = real;
    t->slot[j] = ++t->count;
    return it;
}

int mp_stats_add(mp_stats *s, const mp_play *p)
{
    if (p->at <= 0 || (s->since && p->at < s->since)) return MP_ADD_OLD;
    if (s->rows >= s->max_rows) return MP_ADD_FULL;
    if (p->id && *p->id && seen_before(s, p->id)) return MP_ADD_DUP;
    s->rows++;
    if (!s->oldest || p->at < s->oldest) s->oldest = p->at;

    struct tm tm = local(p->at);
    int y = tm.tm_year + 1900, m = tm.tm_mon + 1;
    long ago = s->today - civil(y, m, tm.tm_mday);
    long months = (long)(s->year - y) * 12 + s->month - m;
    if (ago < 0) { ago = 0; months = 0; }                   // a clock ahead of ours: counted today
    if (ago < DAYS_KEPT && !(s->day_bit[ago / 8] & (1 << ago % 8))) {
        s->day_bit[ago / 8] |= 1 << ago % 8;
        s->days++;
    }
    if (ago < 31) s->per_day[ago]++;
    s->per_month[months < 0 ? 0 : months >= MONTHS_KEPT ? MONTHS_KEPT - 1 : months]++;

    item *it[MP_STATS_KINDS];
    it[MP_STATS_TRACK] = find(s, MP_STATS_TRACK, p->track_key, p->title, p->artist, p->thumb);
    it[MP_STATS_ARTIST] = find(s, MP_STATS_ARTIST, p->artist_key, p->artist, "", p->artist_thumb);
    it[MP_STATS_ALBUM] = find(s, MP_STATS_ALBUM, p->album_key, p->album, p->artist, p->album_thumb);
    for (int k = 0; k < MP_STATS_KINDS; k++) {
        if (!it[k]) continue;
        it[k]->plays++;
        if (p->at > it[k]->last) it[k]->last = p->at;
    }
    return MP_ADD_OK;
}

long mp_stats_plays(const mp_stats *s) { return s->rows; }
long mp_stats_days(const mp_stats *s) { return s->days; }
long mp_stats_distinct(const mp_stats *s, int kind) { return s->t[kind].count; }
int mp_stats_partial(const mp_stats *s) { return s->partial; }
long long mp_stats_oldest(const mp_stats *s) { return s->oldest; }

const char *mp_stats_key(const mp_stats *s, int kind, long i)
{
    return i >= 0 && i < s->t[kind].count && s->t[kind].items[i].real ? s->t[kind].items[i].key : "";
}

void mp_stats_duration(mp_stats *s, long i, long long ms)
{
    if (i >= 0 && i < s->t[MP_STATS_TRACK].count && ms > 0) s->t[MP_STATS_TRACK].items[i].ms = ms;
}

long long mp_stats_ms(const mp_stats *s, long *unknown)
{
    long long sum = 0;
    long known = 0;
    for (long i = 0; i < s->t[MP_STATS_TRACK].count; i++) {
        const item *it = &s->t[MP_STATS_TRACK].items[i];
        if (it->ms <= 0) continue;
        sum += it->ms * it->plays;
        known += it->plays;
    }
    if (unknown) *unknown = s->rows - known;
    return sum;
}

static int before(const item *a, const item *b)
{
    return a->plays != b->plays ? a->plays > b->plays : a->last > b->last;
}

int mp_stats_top(const mp_stats *s, int kind, mp_stats_entry *out, int max)
{
    const table *t = &s->t[kind];
    if (max <= 0) return 0;
    const item **best = malloc(max * sizeof *best);
    if (!best) return 0;
    int n = 0;
    for (long i = 0; i < t->count; i++) {
        const item *it = &t->items[i];
        if (n == max && !before(it, best[n - 1])) continue;
        int at = n < max ? n++ : n - 1;
        while (at > 0 && before(it, best[at - 1])) { best[at] = best[at - 1]; at--; }
        best[at] = it;
    }
    for (int i = 0; i < n; i++) {
        out[i].key = best[i]->real ? best[i]->key : "";
        out[i].title = best[i]->title;
        out[i].sub = best[i]->sub;
        out[i].thumb = best[i]->thumb;
        out[i].plays = best[i]->plays;
        out[i].ms = best[i]->ms;
    }
    free(best);
    return n;
}

int mp_stats_bars(const mp_stats *s, mp_bar *out, int max, int *unit)
{
    int n, u = MP_BAR_DAY;
    long oldest = 0;                                        // months ago of the oldest month with plays
    for (long i = MONTHS_KEPT - 1; i > 0 && !oldest; i--) if (s->per_month[i]) oldest = i;
    if (s->period == MP_PERIOD_WEEK) n = 7;
    else if (s->period == MP_PERIOD_MONTH) n = 30;
    else if (s->period == MP_PERIOD_YEAR) { u = MP_BAR_MONTH; n = 12; }
    else if (oldest < 36) { u = MP_BAR_MONTH; n = oldest < 11 ? 12 : (int)oldest + 1; }
    else { u = MP_BAR_YEAR; n = (int)((oldest - s->month + 12) / 12) + 1; }
    if (n > max) n = max;
    if (unit) *unit = u;
    for (int i = 0; i < n; i++) {
        int ago = n - 1 - i;
        mp_bar *b = &out[i];
        b->plays = 0;
        if (u == MP_BAR_DAY) {
            civil_from(s->today - ago, &b->year, &b->month, &b->day);
            b->plays = s->per_day[ago];
        } else if (u == MP_BAR_MONTH) {
            int m = s->year * 12 + s->month - 1 - ago;
            b->year = m / 12;
            b->month = m % 12 + 1;
            b->day = 1;
            b->plays = s->per_month[ago];
        } else {
            b->year = s->year - ago;
            b->month = b->day = 1;
            for (long k = 0; k < MONTHS_KEPT; k++) {
                long m = (long)s->year * 12 + s->month - 1 - k;
                if (m / 12 == b->year) b->plays += s->per_month[k];
            }
        }
    }
    return n;
}
