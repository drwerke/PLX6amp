/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Alphabet index of a server list sorted by title: the server says how many items start with each character; from
 * those sizes come the position of every letter, so that any part of the list can be requested directly. */
#ifndef MP_INDEX_H
#define MP_INDEX_H

#define MP_INDEX_MAX 256

typedef struct {
    int n;                              /* letters */
    long first[MP_INDEX_MAX + 1];       /* position of the first item of each; first[n] = total */
} mp_index;

/* 0 if the sizes cannot be trusted: none, too many, negative, or not adding up to the total of the list */
int mp_index_build(mp_index *ix, const long *sizes, int n, long total);
/* letter of the item at `pos`, -1 if out of range */
int mp_index_letter(const mp_index *ix, long pos);

#endif
