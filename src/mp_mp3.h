/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Walks the frames of an MPEG audio file: completeness check of a converted download and seeking in a local file. */
#ifndef MP_MP3_H
#define MP_MP3_H

typedef struct {
    long long ms;          /* duration of the complete frames */
    long frames;
    int truncated;         /* the last frame is cut short */
    long long junk;        /* bytes that are neither frames nor ID3 tags */
    long long off, off_ms; /* first frame starting at or after at_ms - one frame: where to start reading, and its time */
} mp_mp3_info;

/* at_ms < 0: no seek position wanted. 0 = the file cannot be read or has no frame */
int mp_mp3_scan(const char *path, long long at_ms, mp_mp3_info *out);
#endif
