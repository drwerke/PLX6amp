/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Volume levelling and sleep fade: ReplayGain tags, and the fixed-point gain applied by the audio callback.
 * The producer publishes one "segment" (ring position + gain) before the samples of each track; the callback switches
 * at exactly that sample, and ramps when the gain of the segment being heard changes. */
#ifndef MP_GAIN_H
#define MP_GAIN_H
#include <stddef.h>
#include <stdint.h>
#include "mp_net.h"

/* ---- loudness data of a track ---- */
enum { MP_RG_TRACK_GAIN = 1, MP_RG_TRACK_PEAK = 2, MP_RG_ALBUM_GAIN = 4, MP_RG_ALBUM_PEAK = 8 };
typedef struct {
    unsigned have;                      /* MP_RG_* */
    int32_t track_mdb, album_mdb;       /* gain in thousandths of dB */
    float track_peak, album_peak;       /* 1.0 = full scale */
} mp_rg;

/* one value, as text ("-6.48 dB", "0.988"); `what` is one MP_RG_* bit. Malformed or absurd values are ignored. */
void mp_rg_value(mp_rg *rg, unsigned what, const char *s, size_t n);
/* one "NAME=value" comment (Vorbis comment, not NUL terminated) */
void mp_rg_comment(mp_rg *rg, const char *s, size_t n);
/* copies into dst what only src has */
void mp_rg_merge(mp_rg *dst, const mp_rg *src);

/* Start of a FLAC file held in `buf`, which begins at byte `base` of the file (0 = the very beginning).
 * 1 = nothing else to read, 0 = read again from *next. */
int mp_rg_flac_head(const uint8_t *buf, size_t n, long long base, mp_rg *rg, long long *next);

/* reads only the beginning of the FLAC at `url` with Range requests: at most 2 of MP_RG_HEAD bytes each */
#define MP_RG_HEAD 65536
void mp_rg_fetch(const mp_net_cfg *cfg, const char *url, const char *headers, int *cancel, mp_rg *rg);

/* MP3: ID3v2.3/2.4 TXXX frames and the ReplayGain fields of the LAME tag, fed with the stream as it arrives */
typedef struct {
    mp_rg rg;
    int state, after, ver;
    uint32_t need, have, skip, left;    /* left: bytes of the ID3 tag not yet consumed */
    char id[4];
    uint8_t buf[512];
} mp_rgscan;
void mp_rgscan_init(mp_rgscan *s);
void mp_rgscan_push(mp_rgscan *s, const void *data, size_t n);

/* ---- choice of the gain ---- */
enum { MP_GAIN_OFF = 0, MP_GAIN_TRACK, MP_GAIN_ALBUM, MP_GAIN_AUTO };
#define MP_GAIN_UNITY 4096              /* Q12 */
#define MP_GAIN_LIMIT 0x10000           /* flag: the peak is unknown, use the soft limiter */
/* neutral: no track with loudness data has ever been met, so those without are left at 0 dB */
typedef struct { int mode; int32_t preamp_mdb, untagged_mdb; int neutral; } mp_gain_cfg;
/* gain (Q12, at most +24 dB) | MP_GAIN_LIMIT. `in_album`: the track is being heard as part of its album, in order. */
int32_t mp_gain_target(const mp_gain_cfg *c, const mp_rg *rg, int in_album);
/* automatic mode: is the track heard as part of its album? (album NULL = no neighbour; index 0 = unknown) */
int mp_gain_in_album(int shuffle, const char *album, int index, const char *prev, int prev_index,
                     const char *next, int next_index);

/* one sample already multiplied by its gain: soft knee above -1 dBFS if `limit`, then clipped to int16 */
#define MP_GAIN_KNEE 29204
static inline int32_t mp_gain_shape(int32_t v, int limit)
{
    if (limit && (v > MP_GAIN_KNEE || v < -MP_GAIN_KNEE)) {
        uint32_t over = (uint32_t)(v < 0 ? -v : v) - MP_GAIN_KNEE, room = 32767 - MP_GAIN_KNEE;
        int32_t a = MP_GAIN_KNEE + (int32_t)(over * room / (over + room));     /* 32 bit: v is below 2^20 */
        v = v < 0 ? -a : a;
    }
    return v > 32767 ? 32767 : v < -32768 ? -32768 : v;
}

/* tags that can be read from the start of a file */
enum { MP_TAGS_FLAC = 1, MP_TAGS_MP3 };

/* ---- the callback side ---- */
#define MP_GAIN_SEGS 64
typedef struct {
    struct { uint32_t pos; int32_t target; int newtrack; } seg[MP_GAIN_SEGS];
    uint32_t count, cur;                /* segments published by the producer / entered by the callback */
    /* gain ramp (Q24 of the Q12 gain) */
    int32_t level, step, goal;
    int limit;
    /* sleep */
    uint32_t fade_serial, fade_seen;
    int32_t fade_frames, fade, fade_step;   /* fade: Q24, 1 << 24 = full volume */
    int stop_after, slept;
} mp_gain;

void mp_gain_init(mp_gain *g);
void mp_gain_reset(mp_gain *g);                 /* new start: no segments; the sleep settings stay. Callback stopped. */
/* producer: 0 = no free slot yet */
int mp_gain_add(mp_gain *g, uint32_t pos, int32_t target, int newtrack);
void mp_gain_set(mp_gain *g, uint32_t index, int32_t target);   /* index = order of publication, from 0 */
void mp_gain_truncate(mp_gain *g, uint32_t pos);                /* the ring was wound back to `pos` */
/* any thread: fade to silence in `frames` (0 = back to full volume) */
void mp_gain_fade(mp_gain *g, int32_t frames);
/* callback: how many of `want` samples may be consumed from ring position `tail` (less when stopping at a track end) */
uint32_t mp_gain_limit(mp_gain *g, uint32_t tail, uint32_t want);
/* callback: applies gain and fade to n samples (stereo, interleaved) that were at ring position `tail` */
void mp_gain_apply(mp_gain *g, int16_t *s, uint32_t n, uint32_t tail);
#endif
