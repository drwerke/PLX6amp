/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Play queue logic, without threads or Objective-C. Every item has a unique id, never reused.
 * The "play order" is what is shown; the "natural order" is what turning shuffle off goes back to.
 * Not thread safe: whoever uses it from several threads must hold a lock. */
#ifndef MP_QUEUE_H
#define MP_QUEUE_H
#include <stdint.h>

enum { MP_REPEAT_OFF = 0, MP_REPEAT_ALL, MP_REPEAT_ONE };

typedef struct mp_queue mp_queue;

mp_queue *mp_queue_new(uint32_t seed);
void mp_queue_free(mp_queue *q);
int mp_queue_count(const mp_queue *q);
int mp_queue_at(const mp_queue *q, int pos);          /* id at the play position, -1 if out of range */
int mp_queue_pos(const mp_queue *q, int id);          /* play position, -1 if absent */
int mp_queue_shuffle(const mp_queue *q);
int mp_queue_repeat(const mp_queue *q);
/* replaces the queue with n items; ids receives the new ids in the given order. Returns the id of item `start`
 * (with shuffle on it becomes the first), -1 if n is not valid. */
int mp_queue_set(mp_queue *q, int n, int start, int *ids);
/* n new items right after `after` (at the end if absent) */
int mp_queue_insert(mp_queue *q, int after, int n, int *ids);
int mp_queue_append(mp_queue *q, int n, int *ids);
void mp_queue_remove(mp_queue *q, int id);
void mp_queue_move(mp_queue *q, int from, int to);     /* play positions */
void mp_queue_set_shuffle(mp_queue *q, int on, int current);
void mp_queue_set_repeat(mp_queue *q, int mode);
/* next one. manual = asked by the user: "repeat one" does not stay on the same item. -1 = end */
int mp_queue_next(const mp_queue *q, int id, int manual);
int mp_queue_prev(const mp_queue *q, int id);
/* for saving: play position of the k-th item in natural order */
int mp_queue_natural(const mp_queue *q, int k);
/* restore: natural[k] as above (NULL = same as play order); ids in play order. 0 = invalid data */
int mp_queue_load(mp_queue *q, int n, const int *natural, int shuffle, int repeat, int *ids);
#endif
