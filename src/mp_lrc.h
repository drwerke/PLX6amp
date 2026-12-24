/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Lyrics as sent by a server, turned into a list of lines. No threads, no Objective-C, never trusts its input.
 * Understood: LRC ([mm:ss.xx]text), plain text, and the Line/Span form as XML (<Line><Span text="" startOffset=""/></Line>)
 * or JSON ({"Line":[{"Span":[{"text":"","startOffset":0}]}]}). */
#ifndef MP_LRC_H
#define MP_LRC_H
#include <stddef.h>

#define MP_LRC_MAX_BYTES (512 * 1024)    /* larger inputs are refused */
#define MP_LRC_MAX_LINES 5000            /* further lines are dropped */
#define MP_LRC_MAX_TEXT 500              /* bytes of a line: longer ones are cut between characters */

typedef struct {
    long long ms;                        /* start of the line; 0 if the lyrics have no times */
    const char *text;                    /* valid UTF-8, "" for a pause */
} mp_lrc_line;

typedef struct {
    int n, timed;                        /* timed: lines are sorted by ms */
    mp_lrc_line *line;
    char *pool;
} mp_lrc;

/* NULL if there is nothing to show (empty, too large, not text, out of memory) */
mp_lrc *mp_lrc_parse(const void *data, size_t len);
void mp_lrc_free(mp_lrc *l);
/* last line started at ms; -1 before the first one or without times */
int mp_lrc_at(const mp_lrc *l, long long ms);
#endif
