// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Walks the indices 0..total-1 of a list on the server, in random order (a permutation: no repetition,
// no list in RAM) or in order, without keeping the tracks. Pure C, single thread.
#ifndef MP_SHUFFLE_H
#define MP_SHUFFLE_H
#include <stdint.h>

#define MP_SH_PENDING 64        // indices taken and not yet arrived, at most

typedef struct {
    uint32_t lo, hi;            // index range of the current round
    uint32_t total;             // last total declared by the server
    uint32_t cursor;            // how many indices of the round have been taken
    uint64_t seed;
    int linear;                 // 1: in order instead of random
    int nfly, nretry;
    uint32_t fly[MP_SH_PENDING], retry[MP_SH_PENDING];
} mp_shuffle;

void mp_shuffle_init(mp_shuffle *s, uint32_t total, uint64_t seed, int linear, uint32_t first);
void mp_shuffle_total(mp_shuffle *s, uint32_t total);        // the library grew or shrank
uint32_t mp_shuffle_perm(uint32_t k, uint32_t n, uint64_t seed);
// up to max indices to request; wrap = start another round when this one ends. 0 = finished (or too many in flight)
int mp_shuffle_take(mp_shuffle *s, uint32_t *idx, int max, int wrap);
void mp_shuffle_done(mp_shuffle *s, uint32_t idx);           // arrived (or does not exist)
void mp_shuffle_fail(mp_shuffle *s, uint32_t idx);           // network error: it will be requested again
void mp_shuffle_recover(mp_shuffle *s);                      // after a restart: in flight -> to be requested
int mp_shuffle_need(int ahead);                              // how many tracks to add with `ahead` in front
#endif
