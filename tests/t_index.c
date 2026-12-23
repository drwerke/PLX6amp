/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Host test of the alphabet index. */
#include "mp_index.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>

int main(void)
{
    mp_index ix;
    long s[] = { 2, 3, 0, 1 }, big[MP_INDEX_MAX + 1] = { 0 }, bad[] = { 4, -1, 3 };
    int round, i;
    assert(mp_index_build(&ix, s, 4, 6));
    assert(ix.first[0] == 0 && ix.first[1] == 2 && ix.first[2] == 5 && ix.first[3] == 5 && ix.first[4] == 6);
    assert(mp_index_letter(&ix, 0) == 0 && mp_index_letter(&ix, 1) == 0 && mp_index_letter(&ix, 2) == 1);
    assert(mp_index_letter(&ix, 4) == 1 && mp_index_letter(&ix, 5) == 3);       /* the empty letter is skipped */
    assert(mp_index_letter(&ix, 6) == -1 && mp_index_letter(&ix, -1) == -1);
    assert(!mp_index_build(&ix, s, 4, 7) && ix.n == 0 && mp_index_letter(&ix, 0) == -1);
    assert(!mp_index_build(&ix, s, 4, 5) && !mp_index_build(&ix, s, 0, 6) && !mp_index_build(&ix, bad, 3, 6));
    assert(!mp_index_build(&ix, big, MP_INDEX_MAX + 1, 1));
    for (round = 0; round < 200; round++) {                                    /* every position, random sizes */
        long sizes[30], total = 0, pos = 0;
        int n = 1 + rand() % 30;
        for (i = 0; i < n; i++) total += sizes[i] = rand() % 500;
        if (!total) continue;
        assert(mp_index_build(&ix, sizes, n, total));
        for (i = 0; i < n; i++) { long k; for (k = 0; k < sizes[i]; k++) assert(mp_index_letter(&ix, pos++) == i); }
    }
    puts("ok    alphabet index: positions, empty letters, sizes that do not add up");
    return 0;
}
