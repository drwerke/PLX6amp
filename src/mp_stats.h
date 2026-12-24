// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Listening statistics from the history of the server: plays are fed one at a time, newest first as the server sends them,
// and only counters per track, artist and album are kept, so memory does not grow with the number of rows beyond the limits.
// Days and months are those of the local time zone (localtime_r). No thread safety: one thread per object.
#ifndef MP_STATS_H
#define MP_STATS_H

enum { MP_PERIOD_WEEK, MP_PERIOD_MONTH, MP_PERIOD_YEAR, MP_PERIOD_ALL };
enum { MP_STATS_TRACK, MP_STATS_ARTIST, MP_STATS_ALBUM, MP_STATS_KINDS };
enum { MP_ADD_OK, MP_ADD_OLD, MP_ADD_DUP, MP_ADD_FULL, MP_ADD_NOMEM };
enum { MP_BAR_DAY, MP_BAR_MONTH, MP_BAR_YEAR };

typedef struct mp_stats mp_stats;

// one row of the history; every string may be NULL or empty. Without a track, artist or album key (deleted items) the
// names are used to tell them apart.
typedef struct {
    long long at;                       // seconds since 1970
    const char *id;                     // identifier of the history row, to drop rows seen twice between two pages
    const char *track_key, *title, *thumb;
    const char *artist_key, *artist, *artist_thumb;
    const char *album_key, *album, *album_thumb;
} mp_play;

typedef struct {
    const char *key;                    // server key, "" when only the name is known
    const char *title, *sub, *thumb;    // sub: artist of a track or album
    long plays;
    long long ms;                       // length of the track (MP_STATS_TRACK only), 0 = unknown
} mp_stats_entry;

typedef struct {
    int year, month, day;               // first day of the bar
    long plays;
} mp_bar;

// first instant of the period (local midnight), 0 for MP_PERIOD_ALL: 7 or 30 days including today, 12 calendar months
long long mp_stats_since(long long now, int period);
// day number of an instant in local time: consecutive days differ by 1, also across changes of the clock
long mp_stats_day(long long at);

// max_rows: plays counted at most; max_keys: different tracks (artists, albums) followed at most
mp_stats *mp_stats_new(long long now, int period, long max_rows, long max_keys);
void mp_stats_free(mp_stats *s);
int mp_stats_add(mp_stats *s, const mp_play *p);        // MP_ADD_*; MP_ADD_FULL: the limit was already reached

long mp_stats_plays(const mp_stats *s);
long mp_stats_days(const mp_stats *s);                  // days with at least one play
long mp_stats_distinct(const mp_stats *s, int kind);
int mp_stats_partial(const mp_stats *s);                // some keys did not fit: rankings are approximate
long long mp_stats_oldest(const mp_stats *s);           // oldest play counted, 0 if none

// track lengths, known only after the rows have been read
const char *mp_stats_key(const mp_stats *s, int kind, long i);      // server key of the i-th item, "" if none
void mp_stats_duration(mp_stats *s, long i, long long ms);          // i-th track
// estimate: sum of the lengths of the plays whose length is known; `unknown` receives the other plays
long long mp_stats_ms(const mp_stats *s, long *unknown);

// the most played, ties by the most recently heard; returns how many
int mp_stats_top(const mp_stats *s, int kind, mp_stats_entry *out, int max);
// the graph, oldest first, up to today: days for the week and the month, months for the year, months or years for "all"
int mp_stats_bars(const mp_stats *s, mp_bar *out, int max, int *unit);

#endif
