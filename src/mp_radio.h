// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Radio: which of the candidate tracks come next. No network and no titles here: the caller says where each candidate
// was found (same artist, similar artist, same style...) and what the server knows about it. Pure C, single thread.
// Deterministic for a given seed.
#ifndef MP_RADIO_H
#define MP_RADIO_H
#include <stddef.h>
#include <stdint.h>

// where a candidate was found, as bits: one found in several places counts for all of them
enum {
    MP_RADIO_SEED = 1,          // the artist the radio started from
    MP_RADIO_SIMILAR = 2,       // an artist the server calls similar
    MP_RADIO_STYLE = 4,
    MP_RADIO_MOOD = 8,
    MP_RADIO_GENRE = 16,
    MP_RADIO_DECADE = 32,
    MP_RADIO_LIBRARY = 64,
    MP_RADIO_FIRST = 128,       // of the element the radio was started on: only to choose the first track
};

#define MP_RADIO_RECENT 500     // tracks of the session remembered
#define MP_RADIO_NEVER 200      // with repeats allowed, the last ones still stay out (fewer if little was played)
#define MP_RADIO_ALBUM_SPAN 20  // among this many tracks...
#define MP_RADIO_PER_ALBUM 2    // ...at most these of one album
#define MP_RADIO_JUST_HEARD (6 * 3600)

typedef struct {
    uint64_t track, artist, album;      // hashes; 0 = unknown (a track must have one)
    unsigned from;                      // MP_RADIO_*
    int year;                           // 0 = unknown
    float rating;                       // the server's 0-10; 0 = not rated
    int plays;
    long long heard;                    // when last listened to, epoch seconds; 0 = never or unknown
} mp_radio_cand;

typedef struct {
    uint64_t rng;
    uint32_t picked;                    // tracks chosen since the start
    int32_t year;                       // of the seed, 0 = unknown
    int32_t n, at;                      // entries in the ring, next to be written
    struct { uint64_t track, artist, album; } recent[MP_RADIO_RECENT];
} mp_radio;

uint64_t mp_radio_hash(const char *s);                  // case of ASCII letters ignored; 0 only for NULL or ""
void mp_radio_init(mp_radio *r, uint64_t seed, int year);
int mp_radio_valid(const mp_radio *r);                  // for a state read back from disk
int mp_radio_known(const mp_radio *r, uint64_t track);
// a track that is in the queue, whoever chose it: it will not be chosen again soon
void mp_radio_note(mp_radio *r, uint64_t track, uint64_t artist, uint64_t album);
// chooses up to `want` of the n candidates, writes their indices into out[] and notes them. previous = artist of the
// track the first one will follow. only = 0, or the bits a candidate must have. repeats = tracks heard long enough ago
// in this session may come back. Returns how many were chosen.
int mp_radio_pick(mp_radio *r, const mp_radio_cand *c, int n, uint64_t previous, long long now, unsigned only,
                  int repeats, int *out, int want);
#endif
