/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Fetches in advance the beginning of the track that "next" would start, so that it starts even if the server is slow.
 * At most one head is held and one fetch runs; each address is tried once. Only for files read with Range.
 * All functions are thread safe and none of them waits for the network (mp_prep_free does). */
#ifndef MP_PREP_H
#define MP_PREP_H
#include "mp_stream.h"

/* asked on the fetch thread before the request and while receiving: 0 = give up, listening needs the network */
typedef int (*mp_prep_keep_fn)(void *ctx);

typedef struct mp_prep mp_prep;

mp_prep *mp_prep_new(const mp_net_cfg *cfg, mp_prep_keep_fn keep, void *ctx);
void mp_prep_free(mp_prep *p);
/* fetches up to `limit` bytes of url, never the whole file. 0 = nothing started: one is running, url is already held
 * or has been tried */
int mp_prep_start(mp_prep *p, const char *url, const char *headers, size_t limit);
/* url is now the track to prepare (NULL = none): whatever is held or running for another one is dropped */
void mp_prep_target(mp_prep *p, const char *url);
/* frees the memory. forget = 0: the address still counts as tried */
void mp_prep_drop(mp_prep *p, int forget);
/* mp_head_fn (mp_player.h): abandons a running fetch; hands over the head held for url */
mp_head *mp_prep_take(void *prep, const char *url);
int mp_prep_busy(mp_prep *p);
size_t mp_prep_bytes(mp_prep *p);      /* held, or being received */
/* where the audio begins after the metadata of a FLAC (fLaC) or MP3 (ID3) file; with only `n` bytes it may be a lower
 * bound beyond n. 0 = nothing recognised. */
long long mp_prep_audio_start(const unsigned char *d, size_t n);
#endif
