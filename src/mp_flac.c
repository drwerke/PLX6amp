/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#define DR_FLAC_IMPLEMENTATION
#define DR_FLAC_NO_STDIO
#define DR_FLAC_NO_OGG
#define DR_FLAC_NO_PICTURE_METADATA_MALLOC   /* artwork is skipped, not loaded */
#include "dr_flac.h"
#include "mp_flac.h"
#include "mp_flacseek.h"
#include <stdlib.h>

#define CHUNK 1024

typedef struct {
    drflac *f;
    mp_stream *s;
    unsigned long long done;
    mp_rg rg;
    int16_t multi[CHUNK * 8];
} flac_dec;

static size_t on_read(void *u, void *buf, size_t n) { return mp_stream_read(((flac_dec *)u)->s, buf, n); }

/* short forward seeks: read and discard; the rest (and backwards) with a Range request */
static drflac_bool32 on_seek(void *u, int offset, drflac_seek_origin origin)
{
    flac_dec *d = u;
    long long target = origin == DRFLAC_SEEK_CUR ? d->s->off + offset : origin == DRFLAC_SEEK_SET ? offset : -1;
    long long left = target - d->s->off;
    unsigned char tmp[4096];
    if (target < 0) return DRFLAC_FALSE;
    if (left < 0 || (left > 96 * 1024 && d->s->length > 0)) return mp_stream_seek(d->s, target) ? DRFLAC_TRUE : DRFLAC_FALSE;
    while (left) {
        size_t n = left > (long long)sizeof tmp ? sizeof tmp : (size_t)left;
        if (mp_stream_read(d->s, tmp, n) != n) return DRFLAC_FALSE;
        left -= (long long)n;
    }
    return DRFLAC_TRUE;
}

static drflac_bool32 on_tell(void *u, drflac_int64 *cur) { *cur = ((flac_dec *)u)->s->off; return DRFLAC_TRUE; }

static void on_meta(void *u, drflac_metadata *m)
{
    flac_dec *d = u;
    drflac_vorbis_comment_iterator it;
    drflac_uint32 len;
    const char *c;
    if (m->type != DRFLAC_METADATA_BLOCK_TYPE_VORBIS_COMMENT) return;
    drflac_init_vorbis_comment_iterator(&it, m->data.vorbis_comment.commentCount, m->data.vorbis_comment.pComments);
    while ((c = drflac_next_vorbis_comment(&it, &len))) mp_rg_comment(&d->rg, c, len);
}

static const mp_rg *flac_gain(void *v) { return &((flac_dec *)v)->rg; }

static void *flac_open(mp_stream *s, int *rate)
{
    flac_dec *d = calloc(1, sizeof *d);
    if (!d) return NULL;
    d->s = s;
    d->f = drflac_open_with_metadata(on_read, on_seek, on_tell, on_meta, d, NULL);
    if (!d->f || !d->f->channels || d->f->channels > 8) {
        if (d->f) drflac_close(d->f);
        free(d);
        return NULL;
    }
    *rate = (int)d->f->sampleRate;
    return d;
}

static int flac_read(void *v, int16_t *out, int frames)
{
    flac_dec *d = v;
    int ch = d->f->channels, n, i;
    if (frames > CHUNK) frames = CHUNK;
    n = (int)drflac_read_pcm_frames_s16(d->f, (drflac_uint64)frames, ch == 2 ? out : d->multi);
    if (ch != 2)     /* mono is doubled; more than 2 channels: the first two are kept */
        for (i = 0; i < n; i++) {
            out[2 * i] = d->multi[i * ch];
            out[2 * i + 1] = d->multi[i * ch + (ch > 1)];
        }
    d->done += (unsigned long long)n;
    if (!n && d->f->totalPCMFrameCount && d->done < d->f->totalPCMFrameCount) return -1;
    return n;
}

static void flac_close(void *v)
{
    flac_dec *d = v;
    drflac_close(d->f);
    free(d);
}

static int fetch(void *u, long long off, unsigned char *buf, size_t n)
{
    return mp_stream_fetch(u, off, buf, n) == MP_FETCH_OK;
}

/* the two points of the seek table around `target`, only as a first guess: nothing here trusts it */
static void table_hint(const drflac *f, long long length, unsigned long long target, mp_flacseek_point *lo,
                       mp_flacseek_point *hi)
{
    unsigned long long last_s = 0, last_b = 0, room = (unsigned long long)(length - (long long)f->firstFLACFramePosInBytes);
    drflac_uint32 i;
    for (i = 0; i < f->seekpointCount && f->pSeekpoints; i++) {
        const drflac_seekpoint *p = &f->pSeekpoints[i];
        if (!p->pcmFrameCount || p->firstPCMFrame >= f->totalPCMFrameCount || p->flacFrameOffset >= room) continue;
        if (p->firstPCMFrame <= last_s || p->flacFrameOffset <= last_b) continue;
        last_s = p->firstPCMFrame; last_b = p->flacFrameOffset;
        if (last_s <= target) { lo->sample = last_s; lo->off = (long long)(f->firstFLACFramePosInBytes + last_b); }
        else { hi->sample = last_s; hi->off = (long long)(f->firstFLACFramePosInBytes + last_b); break; }
    }
}

/* dr_flac continues from the frame that begins at `off` with sample `sample`, up to `target`. Built from its own
 * internal steps, the ones its seeking is made of. */
static int arrive(drflac *f, long long off, unsigned long long sample, unsigned long long target)
{
    drflac_uint64 first = 0;
    if (off > 0x7FFFFFFF || !drflac__seek_to_byte(&f->bs, (drflac_uint64)off)) return 0;
    DRFLAC_ZERO_MEMORY(&f->currentFLACFrame, sizeof f->currentFLACFrame);
    if (!drflac__read_next_flac_frame_header(&f->bs, f->bitsPerSample, &f->currentFLACFrame.header)) return 0;
    drflac__get_pcm_frame_range_of_current_flac_frame(f, &first, NULL);
    if (first != sample || drflac__decode_flac_frame(f) != DRFLAC_SUCCESS) return 0;
    f->currentPCMFrame = first;
    if (drflac__seek_forward_by_pcm_frames(f, target - first) != target - first) return 0;
    f->currentPCMFrame = target;
    return 1;
}

/* Seeking in a streamed file: dr_flac's search would abandon a connection at every step. 1 = done, 0 = the network
 * failed or the seek was cancelled, -1 = not handled here (dr_flac does it, as with a local file). */
static int stream_seek(flac_dec *d, unsigned long long target)
{
    drflac *f = d->f;
    mp_stream *s = d->s;
    mp_flacseek_info in;
    mp_flacseek_point lo, hi;
    mp_flacseek_found at;
    mp_head *held;

    if (s->fd >= 0 || s->length <= 0 || s->length > 0x7FFFFFFF || s->from_head || !f->totalPCMFrameCount ||
        f->container != drflac_container_native) return -1;
    /* inside the frame already decoded */
    if (f->currentFLACFrame.pcmFramesRemaining && target >= f->currentPCMFrame &&
        target - f->currentPCMFrame < f->currentFLACFrame.pcmFramesRemaining) return -1;
    in.rate = f->sampleRate; in.channels = f->channels; in.bits = f->bitsPerSample;
    in.max_block = f->maxBlockSizeInPCMFrames; in.total = f->totalPCMFrameCount;
    in.first = (long long)f->firstFLACFramePosInBytes; in.length = s->length;
    lo.sample = 0; lo.off = in.first;
    hi.sample = in.total; hi.off = in.length;
    table_hint(f, s->length, target, &lo, &hi);

    held = calloc(1, sizeof *held);
    if (held) held->data = malloc(MP_FLACSEEK_WINDOW);
    if (!held || !held->data || !mp_flacseek(&in, lo, hi, target, fetch, s, held->data, &at)) {
        mp_head_free(held);
        return s->err ? 0 : -1;
    }
    held->len = at.len;
    held->length = s->length;
    mp_stream_hold(s, held, at.base, at.off);
    if (arrive(f, at.off, at.sample, target)) return 1;
    if (s->err) return 0;
    /* not what it looked like: start over the ordinary way */
    f->currentPCMFrame = 0;
    drflac__seek_to_first_frame(f);
    return -1;
}

static int flac_seek(void *v, long long ms)
{
    flac_dec *d = v;
    drflac_uint64 frame = (drflac_uint64)ms * d->f->sampleRate / 1000;
    if (d->f->totalPCMFrameCount && frame >= d->f->totalPCMFrameCount) frame = d->f->totalPCMFrameCount - 1;
    int r = stream_seek(d, frame);
    if (!r || (r < 0 && !drflac_seek_to_pcm_frame(d->f, frame))) return 0;
    d->done = frame;
    return 1;
}

const mp_codec mp_codec_flac = { flac_open, flac_read, flac_close, flac_seek, flac_gain };
