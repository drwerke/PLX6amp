/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_index.h"

int mp_index_build(mp_index *ix, const long *sizes, int n, long total)
{
    long at = 0;
    int i;
    ix->n = 0;
    if (n < 1 || n > MP_INDEX_MAX || total < 1) return 0;
    for (i = 0; i < n; i++) {
        if (sizes[i] < 0 || sizes[i] > total - at) return 0;
        ix->first[i] = at;
        at += sizes[i];
    }
    if (at != total) return 0;
    ix->first[n] = at;
    ix->n = n;
    return 1;
}

int mp_index_letter(const mp_index *ix, long pos)
{
    int lo = 0, hi = ix->n - 1;
    if (!ix->n || pos < 0 || pos >= ix->first[ix->n]) return -1;
    while (lo < hi) {                               /* last letter that starts at or before pos */
        int mid = (lo + hi + 1) / 2;
        if (ix->first[mid] <= pos) lo = mid;
        else hi = mid - 1;
    }
    return lo;
}
