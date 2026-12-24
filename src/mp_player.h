/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Engine: network+decoding thread -> 44.1 kHz stereo PCM ring -> mp_player_render (audio callback). */
#ifndef MP_PLAYER_H
#define MP_PLAYER_H
#include <stdint.h>
#include "mp_eq.h"
#include "mp_gain.h"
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
    /* loudness tags found in the stream, after open; NULL if the codec reads none */
    const mp_rg *(*gain)(void *d);
} mp_codec;

typedef struct {
    char url[2048];
    char headers[1536];
    const mp_codec *codec;
    long long duration_ms;     /* 0 = unknown */
    int at_offset;             /* the address already starts at the requested second (transcoding): resume by requesting it again */
    int fallback;              /* if it does not open, ask again with attempt + 1 */
    /* local files: the resolver placed the start itself. Read from byte file_off and drop skip_ms of audio */
    int positioned;
    long long file_off, skip_ms;
    mp_rg rg;                  /* loudness known to the server: used for what the file does not say */
    char tags_url[1024];       /* converted stream: original FLAC whose header may be read for its tags ("" = none) */
    int mode;                  /* the resolver's own note on what it opens (0 = none): see mp_status.mode */
    /* AAC conversion on trial: the server it is asked to ("" = not one). If it fails for good or gives no audio,
     * the track is asked again with no_trial set (needs fallback). */
    char trial[128];
    /* set by the engine before resolve, kept between the attempts at one track */
    int no_trial;
    int trial_status;          /* why: HTTP status of the failed attempt, 200 = no audio from the stream */
} mp_track;

/* Both are called on the decoding thread (next also from the interface, in mp_player_reschedule).
 * resolve: 1 = ready, -1 = skip the item, -2 = network unavailable. With at_offset the address must start at
 * start_ms rounded down to the second (the engine discards the rest). */
typedef int (*mp_resolve_fn)(void *ctx, int item, long long start_ms, int attempt, mp_track *out, int *cancel);
typedef int (*mp_next_fn)(void *ctx, int item);        /* next item, -1 = end of the queue */
/* automatic levelling: 1 = the item is heard as part of its album. Decoding thread and mp_player_set_gain. */
typedef int (*mp_album_fn)(void *ctx, int item);
/* crossfade: 1 = `to`, following `from`, may be faded into it (0 = they join as they are). Decoding thread and the
 * interface calls that reschedule. */
typedef int (*mp_xfade_fn)(void *ctx, int from, int to);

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
    int opening;               /* a track is being asked to the server: nothing else should use the network */
    long long eq_us, eq_audio_us;   /* time spent equalising in the callback, and audio equalised */
    long long mix_us;          /* time spent mixing crossfades (decoding thread, part of neither of the above) */
    uint32_t fades;
    /* about the last mp_player_start */
    int first_ms;              /* from the start (or mp_player_tap) to the first sound, -1 = none yet */
    int wait_ms;               /* time the server took to answer for that track, -1 = not asked or not yet */
    int prepared;              /* 1 = it started from a head fetched in advance */
    /* since the player exists */
    uint32_t underruns_total;
    uint32_t late_calls;       /* audio callbacks that came much later than the block before them lasts */
    uint32_t late_max_ms;      /* longest such interval */
    int mode;                  /* mp_track.mode of the audio being heard, 0 = not known yet */
    /* seeks in streamed originals: how many, and what the last one took from the opening to the point reached */
    uint32_t seeks;
    int seek_requests, seek_kb, seek_ms;
} mp_status;

typedef struct mp_player mp_player;

/* the head fetched in advance for url, handed over to the caller; NULL if there is none. With url NULL nothing is
 * handed over: playback needs the network now, and a fetch still running must be abandoned. Decoding thread. */
typedef mp_head *(*mp_head_fn)(void *ctx, const char *url);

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
/* where heads come from. Only the track asked for by mp_player_start, from its beginning, uses one: tracks that
 * follow on their own are opened as always. */
void mp_player_set_heads(mp_player *p, mp_head_fn take, void *ctx);
/* before mp_player_start, audio stopped: first_ms counts from now */
void mp_player_tap(mp_player *p);
/* before the audio output (re)starts: the pause is not a late callback */
void mp_player_clock_reset(mp_player *p);
void mp_player_render(mp_player *p, int16_t *out, int frames);   /* no locks, allocations or Objective-C */
void mp_player_status(mp_player *p, mp_status *st);
/* volume levelling: takes effect at once, with a short ramp. Also to be called when the queue order changes. */
void mp_player_set_gain(mp_player *p, const mp_gain_cfg *cfg, mp_album_fn album);
/* 1 = a track with loudness data has been decoded (or cfg->neutral was 0): from the next track on, those without
 * data get the chosen level. A track keeps the decision it started with, also across seeks. */
int mp_player_seen_gain(mp_player *p);
/* sleep timer: fade to silence in ms (0 = back to full volume); stop before the next track starts */
void mp_player_fade(mp_player *p, int ms);
void mp_player_stop_after_track(mp_player *p, int on);
int mp_player_slept(const mp_player *p);      /* 1 = stopped at the end of the track */
/* crossfade of ms (0 = off, else 2000..12000) between tracks `allow` accepts. Never for a track followed by itself. */
void mp_player_set_crossfade(mp_player *p, int ms, mp_xfade_fn allow);
/* equaliser: heard at once, without clicks. Gains in thousandths of dB. One thread. */
void mp_player_set_eq(mp_player *p, int on, const int gain_mdb[MP_EQ_BANDS]);
#endif
