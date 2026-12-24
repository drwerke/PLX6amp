// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#include "mp_radio.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

#define NOW 1800000000LL

static mp_radio_cand track(int i, int artist, int album, unsigned from)
{
    mp_radio_cand c;
    memset(&c, 0, sizeof c);
    c.track = 1000 + i;
    c.artist = artist;
    c.album = album;
    c.from = from;
    return c;
}

int main(void)
{
    static mp_radio r, r2;
    static mp_radio_cand c[1200];
    int out[1200];

    assert(!mp_radio_hash("") && !mp_radio_hash(NULL) && mp_radio_hash("ABba") == mp_radio_hash("abBA"));
    assert(mp_radio_hash("a") != mp_radio_hash("b"));

    // same seed, same choice; another seed, another one
    for (int i = 0; i < 60; i++) c[i] = track(i, 1 + i % 6, 100 + i % 20, i % 6 ? MP_RADIO_GENRE : MP_RADIO_SEED);
    mp_radio_init(&r, 42, 0);
    mp_radio_init(&r2, 42, 0);
    int n = mp_radio_pick(&r, c, 60, 0, NOW, 0, 0, out, 20), out2[20];
    assert(n == 20 && mp_radio_pick(&r2, c, 60, 0, NOW, 0, 0, out2, 20) == 20 && !memcmp(out, out2, sizeof out2));
    mp_radio_init(&r2, 43, 0);
    mp_radio_pick(&r2, c, 60, 0, NOW, 0, 0, out2, 20);
    assert(memcmp(out, out2, sizeof out2));

    // no track twice, never the same artist twice in a row, at most two of an album in any twenty
    for (uint64_t seed = 0; seed < 200; seed++) {
        mp_radio_init(&r, seed, 0);
        n = mp_radio_pick(&r, c, 60, 1, NOW, 0, 0, out, 20);
        assert(n == 20 && c[out[0]].artist != 1);
        for (int i = 0; i < n; i++) {
            int same = 0;
            for (int j = 0; j < i; j++) {
                assert(out[i] != out[j]);
                same += c[out[i]].album == c[out[j]].album;
            }
            assert(same < MP_RADIO_PER_ALBUM);
            if (i) assert(c[out[i]].artist != c[out[i - 1]].artist);
        }
    }

    // one artist only: it is played anyway, and the album limit gives way last but one
    for (int i = 0; i < 12; i++) c[i] = track(i, 7, 9, MP_RADIO_SEED);
    mp_radio_init(&r, 1, 0);
    assert(mp_radio_pick(&r, c, 12, 7, NOW, 0, 0, out, 30) == 12);
    // nothing new and no repeats: nothing; with repeats: the older half, none twice in one call
    assert(mp_radio_pick(&r, c, 12, 7, NOW, 0, 0, out, 5) == 0);
    n = mp_radio_pick(&r, c, 12, 7, NOW, 0, 1, out, 30);
    assert(n >= 6 && n <= 12);
    for (int i = 0; i < n; i++)
        for (int j = 0; j < i; j++) assert(out[i] != out[j]);

    // the last 200 of the session never come back, even with repeats allowed
    for (int i = 0; i < 1200; i++) c[i] = track(i, 1 + i % 50, 1 + i, MP_RADIO_GENRE);
    mp_radio_init(&r, 5, 0);
    static uint64_t played[3000];
    int total = 0;
    while (total < 3000) {
        n = mp_radio_pick(&r, c, 1200, 0, NOW, 0, 1, out, 10);
        assert(n == 10);
        for (int i = 0; i < n; i++) played[total++] = c[out[i]].track;
    }
    for (int i = 0; i < total; i++)
        for (int j = i > 200 ? i - 200 : 0; j < i; j++) assert(played[i] != played[j]);
    assert(mp_radio_valid(&r) && r.n == MP_RADIO_RECENT);

    // what is noted (chosen by the user) is not chosen again
    mp_radio_init(&r, 6, 0);
    mp_radio_note(&r, 1000, 1, 1);
    mp_radio_note(&r, 1000, 1, 1);
    assert(r.n == 1 && mp_radio_known(&r, 1000));
    assert(mp_radio_pick(&r, c, 1, 0, NOW, 0, 0, out, 1) == 0);

    // heard a few hours ago: left aside while there is something else
    c[0] = track(0, 1, 1, MP_RADIO_SEED);
    c[1] = track(1, 2, 2, MP_RADIO_LIBRARY);
    c[0].heard = NOW - 3600;
    mp_radio_init(&r, 7, 0);
    assert(mp_radio_pick(&r, c, 2, 0, NOW, 0, 0, out, 1) == 1 && out[0] == 1);
    assert(mp_radio_pick(&r, c, 2, 0, NOW, 0, 0, out, 1) == 1 && out[0] == 0);

    // `only`: the first track of a radio comes from what it was started on
    mp_radio_init(&r, 8, 0);
    c[0].heard = 0;
    assert(mp_radio_pick(&r, c, 2, 0, NOW, MP_RADIO_SEED, 0, out, 2) == 1 && out[0] == 0);

    // weights: the seed counts more at the start; ratings and years are felt
    int seed_first = 0, seed_late = 0, loved = 0, near = 0;
    for (int s = 0; s < 4000; s++) {
        c[0] = track(0, 1, 1, MP_RADIO_SEED);
        c[1] = track(1, 2, 2, MP_RADIO_SIMILAR);
        mp_radio_init(&r, s, 0);
        mp_radio_pick(&r, c, 2, 0, NOW, 0, 0, out, 1);
        seed_first += out[0] == 0;
        mp_radio_init(&r, s, 0);
        r.picked = 500;
        mp_radio_pick(&r, c, 2, 0, NOW, 0, 0, out, 1);
        seed_late += out[0] == 0;
        c[0] = track(0, 1, 1, MP_RADIO_GENRE);
        c[1] = track(1, 2, 2, MP_RADIO_GENRE);
        c[0].rating = 10;
        c[1].rating = 2;
        mp_radio_init(&r, s, 0);
        mp_radio_pick(&r, c, 2, 0, NOW, 0, 0, out, 1);
        loved += out[0] == 0;
        c[0].rating = c[1].rating = 0;
        c[0].year = 1991;
        c[1].year = 1960;
        mp_radio_init(&r, s, 1990);
        mp_radio_pick(&r, c, 2, 0, NOW, 0, 0, out, 1);
        near += out[0] == 0;
    }
    assert(seed_first > 2200 && seed_late < 1400 && seed_late > 600);
    assert(loved > 3900 && near > 2150);

    // a broken state read from disk is refused
    mp_radio_init(&r, 9, 0);
    r.n = 10000;
    assert(!mp_radio_valid(&r));
    r.n = 3;
    r.at = -1;
    assert(!mp_radio_valid(&r));
    puts("ok    radio: repeatable choice, artists and albums apart, no recent repeats, weights");
    return 0;
}
