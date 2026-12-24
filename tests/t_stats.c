// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Listening statistics: days and months in local time, changes of the clock, limits and rankings.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "mp_stats.h"

static int failed;
#define CHECK(c) do { if (!(c)) { printf("FAIL  %s:%d  %s\n", __FILE__, __LINE__, #c); failed = 1; } } while (0)

static long long at(int y, int m, int d, int h, int min)
{
    struct tm tm;
    memset(&tm, 0, sizeof tm);
    tm.tm_year = y - 1900; tm.tm_mon = m - 1; tm.tm_mday = d; tm.tm_hour = h; tm.tm_min = min; tm.tm_isdst = -1;
    return (long long)mktime(&tm);
}

static int play(mp_stats *s, long long when, const char *id, const char *track, const char *artist, const char *album)
{
    mp_play p = { when, id, track, track && *track ? track : "gone song", "/t", "a1", artist, "/a", album, album, "/b" };
    if (!artist || !*artist) p.artist_key = "";
    return mp_stats_add(s, &p);
}

static void zone(const char *tz) { setenv("TZ", tz, 1); tzset(); }

static void times(void)
{
    zone("Europe/Rome");
    // 2026-03-29 02:00 -> 03:00 and 2026-10-25 03:00 -> 02:00
    CHECK(mp_stats_day(at(2026, 3, 29, 23, 59)) == mp_stats_day(at(2026, 3, 29, 0, 0)));
    CHECK(mp_stats_day(at(2026, 3, 30, 0, 0)) == mp_stats_day(at(2026, 3, 29, 23, 59)) + 1);
    CHECK(mp_stats_day(at(2026, 10, 26, 0, 0)) == mp_stats_day(at(2026, 10, 25, 0, 0)) + 1);
    // seven days across the change: local midnight, not 7 * 86400 seconds
    long long now = at(2026, 3, 31, 0, 30);
    CHECK(mp_stats_since(now, MP_PERIOD_WEEK) == at(2026, 3, 25, 0, 0));
    CHECK(mp_stats_since(now, MP_PERIOD_MONTH) == at(2026, 3, 2, 0, 0));
    CHECK(mp_stats_since(now, MP_PERIOD_YEAR) == at(2025, 4, 1, 0, 0));
    CHECK(mp_stats_since(now, MP_PERIOD_ALL) == 0);
    mp_stats *s = mp_stats_new(now, MP_PERIOD_WEEK, 100, 100);
    CHECK(play(s, at(2026, 3, 31, 0, 10), "1", "1", "A", "X") == MP_ADD_OK);
    CHECK(play(s, at(2026, 3, 30, 23, 50), "2", "1", "A", "X") == MP_ADD_OK);
    CHECK(play(s, at(2026, 3, 29, 3, 30), "3", "1", "A", "X") == MP_ADD_OK);
    CHECK(play(s, at(2026, 3, 29, 1, 30), "4", "1", "A", "X") == MP_ADD_OK);
    CHECK(play(s, at(2026, 3, 25, 0, 0), "5", "1", "A", "X") == MP_ADD_OK);
    CHECK(play(s, at(2026, 3, 24, 23, 59), "6", "1", "A", "X") == MP_ADD_OLD);
    CHECK(mp_stats_plays(s) == 5 && mp_stats_days(s) == 4);
    mp_bar bar[64];
    int unit, n = mp_stats_bars(s, bar, 64, &unit);
    CHECK(n == 7 && unit == MP_BAR_DAY);
    CHECK(bar[0].day == 25 && bar[0].plays == 1 && bar[4].day == 29 && bar[4].plays == 2);
    CHECK(bar[5].day == 30 && bar[5].plays == 1 && bar[6].day == 31 && bar[6].plays == 1);
    mp_stats_free(s);
    // the same instants in another zone belong to other days
    long long utc_evening = at(2026, 6, 10, 0, 30);
    zone("America/New_York");
    s = mp_stats_new(utc_evening + 86400, MP_PERIOD_YEAR, 10, 10);
    play(s, utc_evening, "1", "1", "A", "X");
    n = mp_stats_bars(s, bar, 64, &unit);
    CHECK(n == 12 && unit == MP_BAR_MONTH && bar[11].month == 6 && bar[11].plays == 1 && bar[0].year == 2025 && bar[0].month == 7);
    CHECK(mp_stats_day(utc_evening) == mp_stats_day(utc_evening + 86400) - 1);
    mp_stats_free(s);
    zone("UTC");
}

static void ranking(void)
{
    long long now = at(2026, 12, 24, 12, 0);
    mp_stats *s = mp_stats_new(now, MP_PERIOD_ALL, 1000, 100);
    char id[16];
    int k = 0;
#define P(ago, track, artist, album) (snprintf(id, sizeof id, "%d", ++k), play(s, now - (ago), id, track, artist, album))
    P(10, "1", "A", "X"); P(20, "2", "A", "X"); P(30, "2", "A", "X"); P(40, "3", "B", "Y"); P(50, "3", "B", "Y");
    P(60, "", "B", "Y"); P(70, "", "B", "Y"); P(80, "", "", "");                  // deleted: told apart by name
    CHECK(mp_stats_add(s, &(mp_play){ .at = now - 90, .id = "1" }) == MP_ADD_DUP);
    CHECK(mp_stats_plays(s) == 8 && mp_stats_distinct(s, MP_STATS_TRACK) == 5 && !mp_stats_partial(s));
    mp_stats_entry e[10];
    int n = mp_stats_top(s, MP_STATS_TRACK, e, 3);
    CHECK(n == 3 && !strcmp(e[0].key, "2") && e[0].plays == 2 && !strcmp(e[1].key, "3"));   // ties: the latest first
    n = mp_stats_top(s, MP_STATS_TRACK, e, 10);
    CHECK(n == 5 && !strcmp(e[2].key, "") && !strcmp(e[2].title, "gone song") && !strcmp(e[2].sub, "B") && e[2].plays == 2);
    n = mp_stats_top(s, MP_STATS_ALBUM, e, 10);
    CHECK(n == 2 && !strcmp(e[0].key, "Y") && e[0].plays == 4 && !strcmp(e[0].sub, "B"));
    for (long i = 0; i < mp_stats_distinct(s, MP_STATS_TRACK); i++)
        if (*mp_stats_key(s, MP_STATS_TRACK, i)) mp_stats_duration(s, i, 1000 * atoi(mp_stats_key(s, MP_STATS_TRACK, i)));
    long unknown;
    CHECK(mp_stats_ms(s, &unknown) == 1000 + 2 * 2000 + 2 * 3000 && unknown == 3);
    mp_bar bar[64];
    int unit;
    CHECK(mp_stats_bars(s, bar, 64, &unit) == 12 && unit == MP_BAR_MONTH && bar[11].plays == 8);
    CHECK(mp_stats_oldest(s) == now - 80);
    P((long long)5 * 366 * 86400, "1", "A", "X");
    n = mp_stats_bars(s, bar, 64, &unit);
    CHECK(unit == MP_BAR_YEAR && bar[0].year == 2021 && bar[0].plays == 1 && bar[n - 1].year == 2026 && bar[n - 1].plays == 8);
    mp_stats_free(s);
}

// 100,000 rows of 30,000 tracks: bounded tables, nothing lost from the totals
static void big(void)
{
    long long now = at(2026, 12, 24, 12, 0);
    mp_stats *s = mp_stats_new(now, MP_PERIOD_ALL, 100000, 20000);
    char id[24], track[24], title[700];
    memset(title, 'x', sizeof title - 1);
    title[sizeof title - 1] = 0;
    for (long i = 0; i < 100100; i++) {
        snprintf(id, sizeof id, "%ld", i);
        snprintf(track, sizeof track, "%ld", i % 30000);
        mp_play p = { .at = now - i * 600, .id = id, .track_key = track, .title = title, .artist = "A", .album = "X" };
        CHECK(mp_stats_add(s, &p) == (i < 100000 ? MP_ADD_OK : MP_ADD_FULL));
        if (mp_stats_plays(s) > 100000) break;
    }
    CHECK(mp_stats_plays(s) == 100000 && mp_stats_distinct(s, MP_STATS_TRACK) == 20000 && mp_stats_partial(s));
    CHECK(mp_stats_distinct(s, MP_STATS_ARTIST) == 1 && mp_stats_days(s) >= 694);
    mp_stats_entry e[15];
    CHECK(mp_stats_top(s, MP_STATS_TRACK, e, 15) == 15 && e[0].plays == 4 && !strcmp(e[0].key, "0") && strlen(e[0].title) == 300);
    CHECK(mp_stats_top(s, MP_STATS_ARTIST, e, 15) == 1 && e[0].plays == 100000);
    mp_stats_free(s);
}

int main(void)
{
    zone("UTC");
    times();
    ranking();
    big();
    if (!failed) printf("ok    statistics: local days and clock changes, rankings, deleted items, 100,000 rows\n");
    return failed;
}
