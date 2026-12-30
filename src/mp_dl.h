/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Offline downloads: the archive on disk and the thread that fills it, one file at a time.
 *
 * In the folder, one small record per track (t.SERVER.KEY.rec) and per album or playlist (c.SERVER.KEY.col), each
 * replaced atomically, next to the audio files (t.SERVER.KEY.EXT, or .part while incomplete). There is no central index
 * that could be lost: a damaged record is set aside and rebuilt from the collection that lists the track, or from the
 * audio file itself. A file gets its final name only when complete. Nothing the user chose is ever removed on its own.
 *
 * A track asked in AAC keeps the extension mp3 until a verified AAC file has its final name: the record follows the
 * rename, and after a crash in between the file is found by name. If the server's AAC is refused, empty, not ADTS or
 * short, the track becomes MP_DL_TO_MP3 for good.
 *
 * All functions are thread safe. Those that change the archive write to disk: call them off the interface thread. */
#ifndef MP_DL_H
#define MP_DL_H
#include <stddef.h>
#include <sys/types.h>
#include "mp_gain.h"
#include "mp_net.h"

#define MP_DL_ID 65                 /* server and item identifiers: 1..64 letters and digits */

/* mp_dl_item.converted: what is asked to the server. Stored in the records: 0.6.4 takes MP_DL_TO_AAC for a plain
 * conversion and downloads it as MP3 */
enum { MP_DL_ORIGINAL = 0, MP_DL_TO_MP3 = 1, MP_DL_TO_AAC = 2 };

enum { MP_DL_NONE = 0, MP_DL_QUEUED, MP_DL_ACTIVE, MP_DL_DONE, MP_DL_FAILED };
/* why a track failed */
enum { MP_DL_OK = 0, MP_DL_E_NET, MP_DL_E_HTTP, MP_DL_E_INCOMPLETE, MP_DL_E_SIZE, MP_DL_E_DISK, MP_DL_E_REFUSED };
/* what the queue as a whole is doing */
enum { MP_DL_IDLE = 0, MP_DL_RUNNING, MP_DL_PAUSED, MP_DL_WAITING /* no server or network */, MP_DL_HELD /* playback first */,
       MP_DL_RETRYING, MP_DL_FULL_LIMIT, MP_DL_FULL_DISK };

typedef struct {
    char server[MP_DL_ID], key[MP_DL_ID];
    char ext[8];                    /* flac, mp3, aac or m4a. Converted: mp3 until a complete AAC file is there */
    int kbps;                       /* quality asked for, 0 = original */
    int converted;                  /* MP_DL_*; converted by the server: no length, no resume */
    long long size;                 /* size of the original file, 0 = unknown */
    long long duration_ms;
    const void *meta;               /* opaque to this layer */
    size_t meta_len;
} mp_dl_item;

typedef struct {
    int state, percent, error;
    long long bytes;
} mp_dl_info;

typedef struct {
    char url[2048];
    char headers[1536];
    /* converted stream: the original, whose loudness tags are read and kept once the file is complete */
    char tags_url[1024];
    int tags;                       /* MP_TAGS_*, 0 = none */
    int aac;                        /* the address gives AAC (only asked for with MP_DL_TO_AAC) */
} mp_dl_source;

typedef struct {
    const char *dir;                /* created if missing */
    const mp_net_cfg *net;
    void *ctx;
    /* on the download thread: the address of a track. 1 = ready, 0 = not now (network), -1 = the server refuses */
    int (*resolve)(void *ctx, const mp_dl_item *item, mp_dl_source *out, int *cancel);
    void (*changed)(void *ctx);                  /* any thread; may be NULL */
    long long (*free_bytes)(void *ctx);          /* NULL = statvfs */
    ssize_t (*write)(void *ctx, int fd, const void *buf, size_t n);  /* NULL = write(2) */
    int retry_ms;                                /* first wait after a failure, doubled each time (0 = 2000) */
} mp_dl_cfg;

typedef struct mp_dl mp_dl;

mp_dl *mp_dl_open(const mp_dl_cfg *cfg);    /* reads and repairs the archive; NULL only if the folder cannot be used */
int mp_dl_start(mp_dl *d);                  /* starts the thread */
void mp_dl_close(mp_dl *d);

int mp_dl_valid_id(const char *s);
int mp_dl_add(mp_dl *d, const mp_dl_item *item);                       /* a single track; 0 = refused */
/* an album or playlist with its tracks in order; replaces the list of one already there */
int mp_dl_add_collection(mp_dl *d, const char *server, const char *key, const void *meta, size_t meta_len,
                         const mp_dl_item *items, int n);
void mp_dl_remove(mp_dl *d, const char *server, const char *key);      /* a track, also from every collection */
void mp_dl_remove_collection(mp_dl *d, const char *server, const char *key);  /* tracks used elsewhere stay */
void mp_dl_remove_all(mp_dl *d);
void mp_dl_retry(mp_dl *d);                                            /* failed tracks go back in the queue */

void mp_dl_set_paused(mp_dl *d, int paused);
void mp_dl_set_server(mp_dl *d, const char *server);   /* only its tracks are downloaded; NULL = stop for now */
void mp_dl_hold(mp_dl *d, int hold);                   /* playback needs the network */
void mp_dl_set_limits(mp_dl *d, long long limit_bytes, long long reserve_bytes);   /* 0 limit = none */
void mp_dl_kick(mp_dl *d);                             /* network back or space freed: try again now */

int mp_dl_status(mp_dl *d, int *pending, int *failed);
long long mp_dl_usage(mp_dl *d);
unsigned mp_dl_version(mp_dl *d);                      /* changes when tracks or collections are added or removed */
void mp_dl_get(mp_dl *d, const char *server, const char *key, mp_dl_info *out);
/* the file of a downloaded track: 1 = present */
int mp_dl_path(mp_dl *d, const char *server, const char *key, char *path, size_t cap, char ext[8]);
/* quality of a track converted by the server, 0 = original file or not stored */
int mp_dl_converted_kbps(mp_dl *d, const char *server, const char *key);

/* loudness kept with a downloaded track (the tags of the original), merged into what rg already has. Records written
 * without it stay valid. */
void mp_dl_rg(mp_dl *d, const char *server, const char *key, mp_rg *rg);

/* the stored metadata of one track: 1 = there, fn has been called as by the enumerations below */
int mp_dl_meta(mp_dl *d, const char *server, const char *key,
               void (*fn)(void *ctx, const mp_dl_item *item, const mp_dl_info *info, int single), void *ctx);
/* Replaces it: fn receives the present one and returns the new one, in a block from malloc that is taken over, or NULL
 * to leave it. Only the record of the track is written, atomically and in the same format; nothing changes if that
 * fails. 1 = replaced, 0 = no such track or nothing to change, -1 = not written. Writes to disk, and fn must not call
 * back into mp_dl. */
typedef void *(*mp_dl_meta_fn)(void *ctx, const void *meta, size_t len, size_t *new_len);
int mp_dl_edit_meta(mp_dl *d, const char *server, const char *key, mp_dl_meta_fn fn, void *ctx);

/* Enumerations call fn with the lock held: copy and return, do not call back into mp_dl. */
typedef void (*mp_dl_track_fn)(void *ctx, const mp_dl_item *item, const mp_dl_info *info, int single);
typedef void (*mp_dl_coll_fn)(void *ctx, const char *server, const char *key, const void *meta, size_t meta_len,
                              int n, int done);
void mp_dl_tracks(mp_dl *d, mp_dl_track_fn fn, void *ctx);                        /* in the order added */
void mp_dl_collections(mp_dl *d, mp_dl_coll_fn fn, void *ctx);
void mp_dl_members(mp_dl *d, const char *server, const char *key, mp_dl_track_fn fn, void *ctx);
/* state of a collection: 0 = not there; otherwise number of tracks, how many downloaded and failed */
int mp_dl_collection(mp_dl *d, const char *server, const char *key, int *done, int *failed);
#endif
