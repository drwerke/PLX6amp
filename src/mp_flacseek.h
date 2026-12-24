/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Finds the FLAC frame that holds a sample, in a file read by pieces, in few reads: interpolation on the real size of
 * the file, then on what the frames found say. Every frame used is checked with both CRCs of the format. */
#ifndef MP_FLACSEEK_H
#define MP_FLACSEEK_H
#include <stddef.h>

#define MP_FLACSEEK_WINDOW (192 * 1024)   /* bytes of each read */

typedef struct {
    unsigned rate, channels, bits, max_block;     /* STREAMINFO */
    unsigned long long total;                     /* samples */
    long long first, length;                      /* offset of the first frame; size of the file */
} mp_flacseek_info;

typedef struct { unsigned long long sample; long long off; } mp_flacseek_point;

typedef struct {
    long long off;                  /* where the frame begins */
    unsigned long long sample;      /* its first sample */
    long long base;                 /* what the buffer holds: len bytes of the file from base, the frame included */
    size_t len;
} mp_flacseek_found;

/* reads exactly n bytes from offset off; 0 = cannot */
typedef int (*mp_flacseek_fetch)(void *ctx, long long off, unsigned char *buf, size_t n);

/* lo, hi: two points around target for the first guess only (they may be wrong). buf: MP_FLACSEEK_WINDOW bytes.
 * 0 = not found: a read failed, or the file is not as expected */
int mp_flacseek(const mp_flacseek_info *in, mp_flacseek_point lo, mp_flacseek_point hi, unsigned long long target,
                mp_flacseek_fetch fetch, void *ctx, unsigned char *buf, mp_flacseek_found *found);
#endif
