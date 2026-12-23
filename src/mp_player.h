/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Engine: network+decoding thread -> 44.1 kHz stereo PCM ring -> mp_player_render (audio callback). */
#ifndef MP_PLAYER_H
#define MP_PLAYER_H
#include <stdint.h>
#include "mp_net.h"
#include "mp_stream.h"

#define MP_RATE 44100

typedef struct {
    /* opens the decoder on the stream; writes the sample rate. NULL if the format is not handled */
    void *(*open)(mp_stream *s, int *rate);
    /* up to `frames` int16 stereo samples; 0 = end, <0 error */
    int (*read)(void *d, int16_t *out, int frames);
    void (*close)(void *d);
    /* seeks to `ms` from the start; NULL if not possible. 0 = failed */
    int (*seek)(void *d, long long ms);
} mp_codec;

typedef struct {
    char url[2048];
    char headers[1536];
    const mp_codec *codec;
    long long duration_ms;     /* 0 = unknown */
    int at_offset;             /* the address already starts at the requested second (transcoding): resume by requesting it again */
    int fallback;              /* if it does not open, ask again with attempt + 1 */
} mp_track;

/* Both are called on the decoding thread (next also from the interface, in mp_player_reschedule).
 * resolve: 1 = ready, -1 = skip the item, -2 = network unavailable. With at_offset the address must start at
 * start_ms rounded down to the second (the engine discards the rest). */
typedef int (*mp_resolve_fn)(void *ctx, int item, long long start_ms, int attempt, mp_track *out, int *cancel);
typedef int (*mp_next_fn)(void *ctx, int item);        /* next item, -1 = end of the queue */

typedef struct {
    int item;                  /* item being heard, -1 = none yet */
    long long position_ms;
    int finished;              /* queue finished and ring empty */
    int buffering;
    uint32_t buffered_ms;
    uint32_t underruns;
    uint32_t track_errors;
    int last_err, last_status; /* last network or HTTP error */
    uint32_t resumes;
    int net_lost;              /* 1 = decoding stopped because of the network: the queue does not advance */
    long long cpu_us, audio_us;/* CPU of the decoding thread and audio produced */
} mp_status;

typedef struct mp_player mp_player;

/* ring_pow2: int16 samples (2 per instant); prime_ms: how much to buffer before (re)starting */
mp_player *mp_player_new(const mp_net_cfg *cfg, mp_resolve_fn resolve, mp_next_fn next, void *ctx, uint32_t ring_pow2,
                         int prime_ms);
/* stops, empties and restarts from item `item` at time start_ms. Audio must be stopped. */
int mp_player_start(mp_player *p, int item, long long start_ms);
/* after a change to the queue, even while playing: if the track already prepared after the one being heard is no
 * longer the right one, drop it and decode the right one */
void mp_player_reschedule(mp_player *p);
void mp_player_stop(mp_player *p);      /* audio must be stopped */
void mp_player_free(mp_player *p);
void mp_player_render(mp_player *p, int16_t *out, int frames);   /* no locks, allocations or Objective-C */
void mp_player_status(mp_player *p, mp_status *st);
#endif
