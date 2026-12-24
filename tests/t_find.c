/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Tests of mp_find. With the argument "time", also the time of queries over 2000 entries. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "mp_find.h"

static int fails;
#define CHECK(x) do { if (!(x)) { printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #x); fails++; } } while (0)

static int hit(const char *title, const char *artist, const char *album, const char *query)
{
    mp_find *f = mp_find_new();
    mp_find_query q;
    int r;
    mp_find_prepare(&q, query);
    r = mp_find_matches(f, mp_find_add(f, title, artist, album, NULL), &q);
    mp_find_free(f);
    return r;
}

static int folds(const char *in, const char *want)
{
    char out[512];
    mp_find_fold(in, out, sizeof out);
    if (strcmp(out, want)) printf("fold \"%s\" gave \"%s\"\n", in, out);
    return !strcmp(out, want);
}

static double now(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

int main(int argc, char **argv)
{
    CHECK(folds("Beyoncé", "beyonce"));
    CHECK(folds("Beyonce\xcc\x81", "beyonce"));                /* decomposed */
    CHECK(folds("ÀÉÎÕÜÇÑ Straße Ærø Łódź", "aeioucn strasse aero lodz"));
    CHECK(folds("Don’t ‘Stop’ ＡＢＣ　１", "don't 'stop' abc 1"));
    CHECK(folds("ΆΛΦΑ Οδός", "αλφα οδοσ"));
    CHECK(folds("КИНО Ёлка", "кино елка"));
    CHECK(folds("が 한글 中文 🎵", "が 한글 中文 🎵"));         /* untouched */
    CHECK(folds("a\xff\xc3", "a\xff\xc3"));                    /* not UTF-8 */
    CHECK(folds("", ""));
    CHECK(hit("Bohemian Rhapsody", "Queen", "A Night at the Opera", "queen bohemian"));
    CHECK(hit("Bohemian Rhapsody", "Queen", "A Night at the Opera", "  OPERA   rhap "));
    CHECK(!hit("Bohemian Rhapsody", "Queen", "A Night at the Opera", "queen radio"));
    CHECK(!hit("ab", "cd", NULL, "bc"));                       /* not across fields */
    CHECK(!hit("ab", NULL, NULL, "") && !hit("ab", NULL, NULL, "   ") && !hit("ab", NULL, NULL, "\xcc\x81"));
    CHECK(hit("L'amour", NULL, NULL, "l’amour") && hit("L’amour", NULL, NULL, "amour"));
    CHECK(hit("Группа крови", "Кино", NULL, "КРОВИ кино"));
    CHECK(hit("夜に駆ける", "YOASOBI", NULL, "駆 yoasobi"));
    {   /* the album artist, when it differs from the artist of the track */
        mp_find *f = mp_find_new();
        mp_find_query q;
        int i = mp_find_add(f, "Song", "Guest Singer", "The Album", "Main Band");
        CHECK(mp_find_prepare(&q, "main band song") == 3 && mp_find_matches(f, i, &q));
        mp_find_free(f);
    }
    {   /* a buffer too small and a query too long: cut between characters */
        char out[4], big[1000];
        mp_find_query q;
        CHECK(mp_find_fold("aaéé", out, sizeof out) == 3 && !strcmp(out, "aae"));
        CHECK(mp_find_fold("ab中", out, sizeof out) == 2 && !strcmp(out, "ab"));
        CHECK(mp_find_fold("x", out, 0) == 0);
        memset(big, 'a', sizeof big - 1);
        big[sizeof big - 1] = 0;
        CHECK(mp_find_prepare(&q, big) == 1 && strlen(q.word[0]) == sizeof q.buf - 1);
        CHECK(mp_find_prepare(&q, "a b c d e f g h i j k l m n o p q r s") == MP_FIND_WORDS);
    }
    {   /* many entries: numbers stay right after the buffers grew */
        mp_find *f = mp_find_new();
        mp_find_query q;
        char t[96], a[64];
        int i, found = 0, r, runs = argc > 1 && !strcmp(argv[1], "time") ? 1000 : 1;
        double t0, t1, t2;
        t0 = now();
        for (i = 0; i < 2000; i++) {
            snprintf(t, sizeof t, "Canzone numero %d (versione dell’estate – città)", i);
            snprintf(a, sizeof a, "Artista %d", i % 150);
            CHECK(mp_find_add(f, t, a, "Un album dal titolo abbastanza lungo", NULL) == i);
        }
        t1 = now();
        mp_find_prepare(&q, "lungo estate 1999");
        for (r = 0; r < runs; r++) for (found = i = 0; i < 2000; i++) found += mp_find_matches(f, i, &q);
        t2 = now();
        CHECK(found == 1 && mp_find_matches(f, 1999, &q));
        CHECK(!mp_find_matches(f, -1, &q) && !mp_find_matches(f, 2000, &q));
        if (runs > 1) printf("index of 2000: %.2f ms; one query: %.3f ms\n", t1 - t0, (t2 - t1) / runs);
        mp_find_free(f);
    }
    mp_find_free(NULL);
    printf(fails ? "find: %d failure(s)\n" : "find ok\n", fails);
    return fails != 0;
}
