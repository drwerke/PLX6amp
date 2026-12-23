/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_queue.h"
#include <stdlib.h>
#include <string.h>

#define MP_QUEUE_MAX 20000

struct mp_queue {
    int *play, *nat;           /* same ids in two orders */
    int n, cap, next_id, shuffle, repeat;
    uint32_t rnd;
};

mp_queue *mp_queue_new(uint32_t seed)
{
    mp_queue *q = calloc(1, sizeof *q);
    if (q) { q->rnd = seed ? seed : 1; q->next_id = 1; }
    return q;
}

void mp_queue_free(mp_queue *q) { if (!q) return; free(q->play); free(q->nat); free(q); }
int mp_queue_count(const mp_queue *q) { return q->n; }
int mp_queue_at(const mp_queue *q, int pos) { return pos >= 0 && pos < q->n ? q->play[pos] : -1; }
int mp_queue_shuffle(const mp_queue *q) { return q->shuffle; }
int mp_queue_repeat(const mp_queue *q) { return q->repeat; }

static int find(const int *a, int n, int id)
{
    int i;
    for (i = 0; i < n; i++) if (a[i] == id) return i;
    return -1;
}

int mp_queue_pos(const mp_queue *q, int id) { return find(q->play, q->n, id); }

static int reserve(mp_queue *q, int n)
{
    int *p, cap = q->cap ? q->cap : 64;
    if (n > MP_QUEUE_MAX) return 0;
    if (n <= q->cap) return 1;
    while (cap < n) cap *= 2;
    p = realloc(q->play, (size_t)cap * sizeof *p);
    if (!p) return 0;
    q->play = p;
    p = realloc(q->nat, (size_t)cap * sizeof *p);
    if (!p) return 0;
    q->nat = p;
    q->cap = cap;
    return 1;
}

static uint32_t rnd(mp_queue *q, uint32_t n)      /* xorshift32 */
{
    q->rnd ^= q->rnd << 13; q->rnd ^= q->rnd >> 17; q->rnd ^= q->rnd << 5;
    return q->rnd % n;
}

static void shuffle_from(mp_queue *q, int first)
{
    int i;
    for (i = q->n - 1; i > first; i--) {
        int j = first + (int)rnd(q, (uint32_t)(i - first + 1)), t = q->play[i];
        q->play[i] = q->play[j]; q->play[j] = t;
    }
}

static void to_front(mp_queue *q, int id)
{
    int i = find(q->play, q->n, id);
    if (i <= 0) return;
    memmove(q->play + 1, q->play, (size_t)i * sizeof *q->play);
    q->play[0] = id;
}

int mp_queue_set(mp_queue *q, int n, int start, int *ids)
{
    int i, id;
    if (n <= 0 || !reserve(q, n)) return -1;
    if (start < 0 || start >= n) start = 0;
    for (i = 0; i < n; i++) {
        q->play[i] = q->nat[i] = q->next_id++;
        if (ids) ids[i] = q->play[i];
    }
    q->n = n;
    id = q->play[start];
    if (q->shuffle) { to_front(q, id); shuffle_from(q, 1); }
    return id;
}

static void gap(int *a, int n, int at, int len) { memmove(a + at + len, a + at, (size_t)(n - at) * sizeof *a); }

int mp_queue_insert(mp_queue *q, int after, int n, int *ids)
{
    int i, p, k;
    if (n <= 0 || !reserve(q, q->n + n)) return 0;
    p = find(q->play, q->n, after);
    k = find(q->nat, q->n, after);
    p = p < 0 ? q->n : p + 1;
    k = k < 0 ? q->n : k + 1;
    gap(q->play, q->n, p, n);
    gap(q->nat, q->n, k, n);
    for (i = 0; i < n; i++) {
        q->play[p + i] = q->nat[k + i] = q->next_id++;
        if (ids) ids[i] = q->play[p + i];
    }
    q->n += n;
    return 1;
}

int mp_queue_append(mp_queue *q, int n, int *ids) { return mp_queue_insert(q, -1, n, ids); }

static void drop(int *a, int n, int id)
{
    int i = find(a, n, id);
    if (i >= 0) memmove(a + i, a + i + 1, (size_t)(n - i - 1) * sizeof *a);
}

void mp_queue_remove(mp_queue *q, int id)
{
    if (find(q->play, q->n, id) < 0) return;
    drop(q->play, q->n, id);
    drop(q->nat, q->n, id);
    q->n--;
}

void mp_queue_move(mp_queue *q, int from, int to)
{
    int id;
    if (from < 0 || from >= q->n || to < 0 || to >= q->n || from == to) return;
    id = q->play[from];
    if (from < to) memmove(q->play + from, q->play + from + 1, (size_t)(to - from) * sizeof *q->play);
    else memmove(q->play + to + 1, q->play + to, (size_t)(from - to) * sizeof *q->play);
    q->play[to] = id;
    if (!q->shuffle) memcpy(q->nat, q->play, (size_t)q->n * sizeof *q->nat);
}

void mp_queue_set_shuffle(mp_queue *q, int on, int current)
{
    on = !!on;
    if (on == q->shuffle) return;
    q->shuffle = on;
    if (!q->n) return;
    if (on) {
        int has = find(q->play, q->n, current) >= 0;
        if (has) to_front(q, current);
        shuffle_from(q, has ? 1 : 0);
    } else memcpy(q->play, q->nat, (size_t)q->n * sizeof *q->play);
}

void mp_queue_set_repeat(mp_queue *q, int mode) { q->repeat = mode >= MP_REPEAT_OFF && mode <= MP_REPEAT_ONE ? mode : 0; }

int mp_queue_next(const mp_queue *q, int id, int manual)
{
    int p = find(q->play, q->n, id);
    if (p < 0) return -1;
    if (q->repeat == MP_REPEAT_ONE && !manual) return id;
    if (p + 1 < q->n) return q->play[p + 1];
    return q->repeat != MP_REPEAT_OFF ? q->play[0] : -1;
}

int mp_queue_prev(const mp_queue *q, int id)
{
    int p = find(q->play, q->n, id);
    if (p < 0) return -1;
    if (p > 0) return q->play[p - 1];
    return q->repeat != MP_REPEAT_OFF ? q->play[q->n - 1] : -1;
}

int mp_queue_natural(const mp_queue *q, int k) { return k >= 0 && k < q->n ? find(q->play, q->n, q->nat[k]) : -1; }

int mp_queue_load(mp_queue *q, int n, const int *natural, int shuffle, int repeat, int *ids)
{
    int i;
    char *seen;
    if (n <= 0 || !reserve(q, n)) return 0;
    if (natural) {
        seen = calloc((size_t)n, 1);
        if (!seen) return 0;
        for (i = 0; i < n; i++) {
            if (natural[i] < 0 || natural[i] >= n || seen[natural[i]]) { free(seen); return 0; }
            seen[natural[i]] = 1;
        }
        free(seen);
    }
    for (i = 0; i < n; i++) {
        q->play[i] = q->next_id++;
        if (ids) ids[i] = q->play[i];
    }
    for (i = 0; i < n; i++) q->nat[i] = q->play[natural ? natural[i] : i];
    q->n = n;
    q->shuffle = !!shuffle;
    mp_queue_set_repeat(q, repeat);
    return 1;
}
