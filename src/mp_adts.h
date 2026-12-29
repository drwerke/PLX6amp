/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Walks the frames of an AAC file in ADTS form: completeness check of a converted download and seeking in a local file.
 * Reads headers only, no decoder. */
#ifndef MP_ADTS_H
#define MP_ADTS_H

typedef struct {
    long long ms;          /* duration of the complete frames: samples / sampling rate of the headers */
    long frames;
    int truncated;         /* the last frame is cut short */
    long long junk;        /* bytes that are neither frames nor ID3 tags */
    long long lead;        /* those of them before the first frame: 0 for a stream that starts as ADTS */
    long long off, off_ms; /* first frame starting at or after at_ms - one frame: where to start reading, and its time */
} mp_adts_info;

/* at_ms < 0: no seek position wanted. 0 = the file cannot be read or has no frame */
int mp_adts_scan(const char *path, long long at_ms, mp_adts_info *out);
#endif
