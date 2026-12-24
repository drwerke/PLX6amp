// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#include "mp_radio.h"
#include <stdlib.h>
#include <string.h>

uint64_t mp_radio_hash(const char *s)
{
    uint64_t h = 1469598103934665603ULL;                // FNV-1a
    if (!s || !*s) return 0;
    for (; *s; s++) {
        unsigned char c = (unsigned char)*s;
        if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
        h = (h ^ c) * 1099511628211ULL;
    }
    return h ? h : 1;
}

static double uniform(mp_radio *r)                      // (0, 1]
{
    uint64_t x = r->rng += 0x9E3779B97F4A7C15ULL;
    x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ULL;
    x = (x ^ (x >> 27)) * 0x94D049BB133111EBULL;
    x ^= x >> 31;
    return ((x >> 11) + 1) / 9007199254740992.0;
}

void mp_radio_init(mp_radio *r, uint64_t seed, int year)
{
    memset(r, 0, sizeof *r);
    r->rng = seed;
    r->year = year;
}

int mp_radio_valid(const mp_radio *r)
{
    return r->n >= 0 && r->n <= MP_RADIO_RECENT && r->at >= 0 && r->at < MP_RADIO_RECENT &&
           (r->n == MP_RADIO_RECENT || r->at == r->n);
}

// the k-th entry counting back from the latest (0)
static int back(const mp_radio *r, int k) { return (r->at - 1 - k + 2 * MP_RADIO_RECENT) % MP_RADIO_RECENT; }

// how many tracks ago, -1 = not in the ring
static int age(const mp_radio *r, uint64_t track)
{
    for (int k = 0; k < r->n; k++)
        if (r->recent[back(r, k)].track == track) return k;
    return -1;
}

int mp_radio_known(const mp_radio *r, uint64_t track) { return age(r, track) >= 0; }

static void push(mp_radio *r, uint64_t track, uint64_t artist, uint64_t album)
{
    r->recent[r->at].track = track;
    r->recent[r->at].artist = artist;
    r->recent[r->at].album = album;
    r->at = (r->at + 1) % MP_RADIO_RECENT;
    if (r->n < MP_RADIO_RECENT) r->n++;
}

void mp_radio_note(mp_radio *r, uint64_t track, uint64_t artist, uint64_t album)
{
    if (track && age(r, track) < 0) push(r, track, artist, album);
}

static double weight(const mp_radio *r, const mp_radio_cand *c)
{
    // the seed weighs most at the start and then makes room, without ever disappearing
    double w = 0;
    if (c->from & MP_RADIO_SEED) w += 1.0 + 3.0 * 15 / (15 + r->picked);
    if (c->from & MP_RADIO_SIMILAR) w += 2.5;
    if (c->from & MP_RADIO_STYLE) w += 2.0;
    if (c->from & MP_RADIO_MOOD) w += 1.2;
    if (c->from & MP_RADIO_GENRE) w += 1.2;
    if (c->from & MP_RADIO_DECADE) w += 0.3;
    if (c->from & MP_RADIO_LIBRARY) w += 0.1;
    if (!w) w = 0.1;
    if (r->year && c->year) {
        int d = abs(c->year - r->year);
        w *= d <= 3 ? 1.4 : d <= 8 ? 1.15 : 1.0;
    }
    if (c->rating > 0) w *= c->rating <= 2 ? 0.03 : c->rating <= 4 ? 0.2 : c->rating >= 9 ? 1.7 : c->rating >= 7 ? 1.4 : 1.0;
    w *= 1.0 + 0.04 * (c->plays > 10 ? 10 : c->plays < 0 ? 0 : c->plays);
    // an artist already heard a few tracks ago steps back
    int again = 0;
    for (int k = 0; k < r->n && k < 8 && c->artist; k++) again += r->recent[back(r, k)].artist == c->artist;
    return w / (1 + 2 * again);
}

static int album_full(const mp_radio *r, uint64_t album)
{
    int n = 0;
    for (int k = 0; album && k < r->n && k < MP_RADIO_ALBUM_SPAN - 1; k++) n += r->recent[back(r, k)].album == album;
    return n >= MP_RADIO_PER_ALBUM;
}

int mp_radio_pick(mp_radio *r, const mp_radio_cand *c, int n, uint64_t previous, long long now, unsigned only,
                  int repeats, int *out, int want)
{
    int got = 0;
    // repeats: only what is older than this many tracks (half of the session while it is short)
    int keep = r->n / 2 < MP_RADIO_NEVER ? r->n / 2 : MP_RADIO_NEVER;
    while (got < want) {
        int chosen = -1;
        // rules are dropped one at a time, the least important first: just heard, album limit, same artist twice,
        // and last (if allowed) a track already heard in this session
        for (int level = 0; level < (repeats ? 4 : 3) && chosen < 0; level++) {
            double total = 0;
            for (int i = 0; i < n; i++) {
                const mp_radio_cand *t = c + i;
                if (!t->track || (only && !(t->from & only))) continue;
                int a = age(r, t->track);
                if (a >= 0) {
                    int taken = 0;
                    for (int j = 0; j < got; j++) taken |= c[out[j]].track == t->track;
                    if (level < 3 || taken || a < keep) continue;
                }
                if (level < 1 && t->heard && now - t->heard < MP_RADIO_JUST_HEARD) continue;
                if (level < 2 && album_full(r, t->album)) continue;
                if (level < 3 && previous && t->artist == previous) continue;
                double w = weight(r, t);
                total += w;
                if (uniform(r) * total <= w) chosen = i;        // weighted choice in one pass
            }
            // nothing left but the same artist: better that than silence
            if (chosen < 0 && level == 2) {
                for (int i = 0; i < n; i++) {
                    const mp_radio_cand *t = c + i;
                    if (!t->track || (only && !(t->from & only)) || age(r, t->track) >= 0) continue;
                    double w = weight(r, t);
                    total += w;
                    if (uniform(r) * total <= w) chosen = i;
                }
            }
        }
        if (chosen < 0) break;
        out[got++] = chosen;
        previous = c[chosen].artist;
        push(r, c[chosen].track, c[chosen].artist, c[chosen].album);
        r->picked++;
    }
    return got;
}
