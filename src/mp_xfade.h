/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Crossfade between tracks. The end of a track is already in the ring buffer, seconds ahead of the listener, when the
 * next one starts decoding: the beginning of the next one is decoded into a separate buffer and, only once it is all
 * there, mixed over that end in place. So nothing is ever held back: on a slow network the ring plays on unchanged and
 * the tracks follow each other as without crossfade. The original end is kept, to undo the mix if the queue changes.
 * Equal-power curve; each side has its own volume-levelling gain already applied to the mixed samples. */
#ifndef MP_XFADE_H
#define MP_XFADE_H
#include <stdint.h>
#include "tgl_ring.h"

#define MP_XF_MIN_MS 2000
#define MP_XF_MAX_MS 12000
#define MP_XF_SHORTEST 44100            /* frames: a shorter fade is not worth doing */
#define MP_XF_MARGIN 16384              /* frames kept between the reader and the first sample rewritten */
#define MP_XF_GIVE_UP (4 * 44100)       /* frames left to play below which the next track is too slow */

/* fade-out and fade-in weights (Q15) of frame i of n */
void mp_xfade_curve(uint32_t i, uint32_t n, int32_t *out, int32_t *in);
/* mixes `frames` of b over the ring from position `pos` (in samples); ga / gb are gain targets as in mp_gain; the
 * samples replaced are copied into `saved` (2 * frames). The caller guarantees the reader is not there. */
void mp_xfade_mix(tgl_ring *r, uint32_t pos, const int16_t *b, uint32_t frames, int32_t ga, int32_t gb, int16_t *saved);
void mp_xfade_restore(tgl_ring *r, uint32_t pos, const int16_t *saved, uint32_t samples);
#endif
