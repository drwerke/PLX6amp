/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Search in the downloads: text compared without regard to case, accents or the shape of apostrophes; every word of the
 * query must appear, in any order, in one of the fields of an entry. An index is filled once and then only read. */
#ifndef MP_FIND_H
#define MP_FIND_H
#include <stddef.h>

#define MP_FIND_WORDS 16            /* further words of a query are ignored */

typedef struct mp_find mp_find;
typedef struct {
    char buf[256];                  /* folded; a longer query is cut between characters */
    const char *word[MP_FIND_WORDS];
    int n;
} mp_find_query;

/* The folded form of `in` (UTF-8). Writes at most cap bytes, ending in 0, never half a character; returns the bytes
 * written. 3 * strlen(in) + 1 is always enough. */
size_t mp_find_fold(const char *in, char *out, size_t cap);

mp_find *mp_find_new(void);
void mp_find_free(mp_find *f);
/* returns the number of the entry (0, 1, ...), -1 without memory. Fields may be NULL. */
int mp_find_add(mp_find *f, const char *title, const char *artist, const char *album, const char *album_artist);
/* returns the number of words; with none nothing matches */
int mp_find_prepare(mp_find_query *q, const char *text);
int mp_find_matches(const mp_find *f, int i, const mp_find_query *q);
#endif
