// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#include "mp_shuffle.h"
#include <string.h>

#define LOW 6           // below this many tracks ahead, refill...
#define FULL 12         // ...up to this many

static uint64_t mix(uint64_t x)
{
    x += 0x9E3779B97F4A7C15ULL;
    x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ULL;
    x = (x ^ (x >> 27)) * 0x94D049BB133111EBULL;
    return x ^ (x >> 31);
}

// Feistel network on the smallest square of powers of 2 that contains n; repeated while outside [0, n)
uint32_t mp_shuffle_perm(uint32_t k, uint32_t n, uint64_t seed)
{
    int half = 1, r;
    uint32_t mask, x = k, a, b, t;
    if (n < 2 || k >= n) return 0;
    while (half < 16 && (1ULL << (2 * half)) < n) half++;
    mask = (1u << half) - 1;
    do {
        a = x >> half;
        b = x & mask;
        for (r = 0; r < 6; r++) {
            t = a ^ ((uint32_t)mix(seed ^ ((uint64_t)r << 32) ^ b) & mask);
            a = b;
            b = t;
        }
        x = (a << half) | b;
    } while (x >= n);
    return x;
}

void mp_shuffle_init(mp_shuffle *s, uint32_t total, uint64_t seed, int linear, uint32_t first)
{
    memset(s, 0, sizeof *s);
    s->hi = s->total = total;
    s->seed = seed;
    s->linear = !!linear;
    s->cursor = linear ? (first < total ? first : total) : 0;
}

void mp_shuffle_total(mp_shuffle *s, uint32_t total) { s->total = total; }

int mp_shuffle_take(mp_shuffle *s, uint32_t *idx, int max, int wrap)
{
    int n = 0, wrapped = 0;
    while (n < max && s->nfly + s->nretry < MP_SH_PENDING && s->nfly < MP_SH_PENDING) {
        uint32_t i, size = s->hi > s->lo ? s->hi - s->lo : 0;
        if (s->nretry) {
            i = s->retry[0];
            memmove(s->retry, s->retry + 1, (size_t)--s->nretry * sizeof *s->retry);
        } else if (s->cursor < size) {
            i = s->lo + (s->linear ? s->cursor : mp_shuffle_perm(s->cursor, size, s->seed));
            s->cursor++;
        } else {
            if (n) break;                        // one take never mixes two rounds
            if (s->total > s->hi) {              // first the tracks that arrived during the round
                s->lo = s->hi;
            } else {
                if (!wrap || !s->total || wrapped++) break;
                s->lo = 0;
            }
            s->hi = s->total;
            s->cursor = 0;
            s->seed = mix(s->seed);
            continue;
        }
        if (i >= s->total) continue;             // the library shrank
        s->fly[s->nfly++] = i;
        idx[n++] = i;
    }
    return n;
}

static int unfly(mp_shuffle *s, uint32_t idx)
{
    int i;
    for (i = 0; i < s->nfly; i++)
        if (s->fly[i] == idx) {
            memmove(s->fly + i, s->fly + i + 1, (size_t)(--s->nfly - i) * sizeof *s->fly);
            return 1;
        }
    return 0;
}

void mp_shuffle_done(mp_shuffle *s, uint32_t idx) { unfly(s, idx); }

void mp_shuffle_fail(mp_shuffle *s, uint32_t idx)
{
    if (unfly(s, idx) && s->nretry < MP_SH_PENDING) s->retry[s->nretry++] = idx;
}

void mp_shuffle_recover(mp_shuffle *s)
{
    while (s->nfly) mp_shuffle_fail(s, s->fly[0]);
}

int mp_shuffle_need(int ahead) { return ahead < LOW ? FULL - (ahead < 0 ? 0 : ahead) : 0; }
