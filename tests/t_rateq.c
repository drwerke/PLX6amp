// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Ratings waiting for the server. Usage: rateq_test FILE (a scratch file)
#include "mp_rateq.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static void write_file(const char *path, const void *data, size_t n)
{
    FILE *f = fopen(path, "w");
    assert(f && fwrite(data, 1, n, f) == n);
    fclose(f);
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    const char *path = argv[1];
    unlink(path);
    mp_rateq *q = mp_rateq_new(3);

    // only the last rating of a track, with the value the server had before the first one
    assert(mp_rateq_put(q, "srvA", "1", 100, 60) && mp_rateq_put(q, "srvA", "1", 0, 100) && mp_rateq_count(q) == 1);
    const mp_rate *r = mp_rateq_find(q, "srvA", "1");
    assert(r && r->rating == 0 && r->previous == 60);       // removing is a rating
    // invalid identifiers are refused
    char big[80];
    memset(big, 'a', sizeof big);
    big[79] = 0;
    assert(!mp_rateq_put(q, "", "1", 10, 0) && !mp_rateq_put(q, "a b", "1", 10, 0) && !mp_rateq_put(q, "a", big, 10, 0) &&
           !mp_rateq_put(q, NULL, "1", 10, 0) && !mp_rateq_put(q, "a", "1/2", 10, 0));
    // the same key on another server is another track; never offered to the wrong server
    assert(mp_rateq_put(q, "srvB", "1", 80, 0) && mp_rateq_count(q) == 2);
    assert(!strcmp(mp_rateq_next(q, "srvB")->server, "srvB") && !mp_rateq_next(q, "srvC") && !mp_rateq_next(q, NULL));
    // full: the oldest goes
    mp_rateq_put(q, "srvA", "2", 40, 0);
    mp_rateq_put(q, "srvA", "1", 20, 0);        // renewed: now the newest
    mp_rateq_put(q, "srvA", "3", 40, 0);
    assert(mp_rateq_count(q) == 3 && !mp_rateq_find(q, "srvB", "1") && mp_rateq_find(q, "srvA", "1"));

    // outcomes
    int later[] = { 0, 100, 302, 408, 425, 429, 500, 502, 503, 599 }, refused[] = { 400, 403, 404, 410, 422, 499 };
    for (unsigned i = 0; i < sizeof later / sizeof *later; i++) assert(mp_rate_outcome(later[i]) == MP_RATE_LATER);
    for (unsigned i = 0; i < sizeof refused / sizeof *refused; i++) assert(mp_rate_outcome(refused[i]) == MP_RATE_REFUSED);
    assert(mp_rate_outcome(200) == MP_RATE_SENT && mp_rate_outcome(204) == MP_RATE_SENT && mp_rate_outcome(401) == MP_RATE_AUTH);

    // queue: 2, 1, 3
    assert(!strcmp(mp_rateq_next(q, "srvA")->key, "2"));
    assert(mp_rateq_done(q, "srvA", "2", 40, 0, NULL) == MP_RATE_LATER && !strcmp(mp_rateq_next(q, "srvA")->key, "2"));
    assert(mp_rateq_done(q, "srvA", "2", 40, 401, NULL) == MP_RATE_AUTH && !strcmp(mp_rateq_next(q, "srvA")->key, "2"));
    assert(mp_rateq_done(q, "srvA", "2", 40, 503, NULL) == MP_RATE_LATER && !strcmp(mp_rateq_next(q, "srvA")->key, "1"));
    assert(mp_rateq_count(q) == 3);
    // changed while being sent: kept, and what was accepted is now the server's value
    mp_rateq_put(q, "srvA", "1", 60, 0);
    assert(mp_rateq_done(q, "srvA", "1", 20, 200, NULL) == MP_RATE_SENT);
    r = mp_rateq_find(q, "srvA", "1");
    assert(r && r->rating == 60 && r->previous == 20);
    int revert = -1;
    assert(mp_rateq_done(q, "srvA", "1", 20, 404, &revert) == MP_RATE_AGAIN && revert == -1 && mp_rateq_count(q) == 3);
    mp_rateq_set_previous(q, "srvA", "1", 80);
    assert(mp_rateq_done(q, "srvA", "1", 60, 404, &revert) == MP_RATE_REFUSED && revert == 80 && mp_rateq_count(q) == 2);
    assert(mp_rateq_done(q, "srvA", "3", 40, 200, NULL) == MP_RATE_SENT && mp_rateq_count(q) == 1);
    assert(mp_rateq_done(q, "srvA", "9", 40, 404, &revert) == MP_RATE_AGAIN);

    // saved and read back, in order
    mp_rateq_put(q, "srvB", "7", 100, 30);
    assert(mp_rateq_save(q, path));
    char tmp[1100];
    snprintf(tmp, sizeof tmp, "%s.tmp", path);
    assert(access(tmp, F_OK));
    mp_rateq *p = mp_rateq_new(MP_RATEQ_MAX);
    mp_rateq_load(p, path);
    assert(mp_rateq_count(p) == 2 && !strcmp(mp_rateq_next(p, "srvA")->key, "2"));
    r = mp_rateq_find(p, "srvB", "7");
    assert(r && r->rating == 100 && r->previous == 30);
    assert(!mp_rateq_save(q, "/nonexistent/x"));
    mp_rateq_free(p);

    // damaged files: nothing crashes, only sensible lines are taken
    const char bad[] = "plx6amp-ratings 1\nsrv 1 50 0\nsrv 2 500 0\nsrv 3 -1 0\nsrv 4 50\nsrv 5 50 0 9\n\n"
                       "s/v 6 50 0\nsrv 7 50 0";
    write_file(path, bad, sizeof bad - 1);
    p = mp_rateq_new(MP_RATEQ_MAX);
    mp_rateq_load(p, path);
    assert(mp_rateq_count(p) == 1 && mp_rateq_find(p, "srv", "1"));
    mp_rateq_free(p);
    static char junk[20000];
    srand(1);
    for (int round = 0; round < 50; round++) {
        size_t head = round & 1 ? 18 : 0;
        memcpy(junk, "plx6amp-ratings 1\n", head);
        for (size_t i = head; i < sizeof junk; i++) junk[i] = (char)(rand() % (round < 25 ? 256 : 12) + (round < 25 ? 0 : '\n'));
        write_file(path, junk, sizeof junk);
        p = mp_rateq_new(MP_RATEQ_MAX);
        mp_rateq_load(p, path);
        mp_rateq_free(p);
    }
    // more lines than the limit: the newest are kept
    FILE *f = fopen(path, "w");
    fputs("plx6amp-ratings 1\n", f);
    for (int i = 0; i < 700; i++) fprintf(f, "srv %d 100 0\n", i);
    fclose(f);
    p = mp_rateq_new(MP_RATEQ_MAX);
    mp_rateq_load(p, path);
    assert(mp_rateq_count(p) == MP_RATEQ_MAX && !mp_rateq_find(p, "srv", "199") && mp_rateq_find(p, "srv", "200"));
    mp_rateq_free(p);
    unlink(path);
    mp_rateq_free(q);
    puts("ratings queue: ok");
    return 0;
}
