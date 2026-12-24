/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_ios.h"
#include "mp_fmt.h"
#include <AudioToolbox/AudioToolbox.h>
#include <stdlib.h>
#include <string.h>

#define NEED_MORE 'more'
#define READ_CHUNK 4096
#define QCAP (64 * 1024)
#define QPKT 512

typedef struct {
    mp_stream *s;
    AudioFileStreamID fs;
    AudioConverterRef conv;
    AudioStreamBasicDescription in;
    int eof, failed, channels;
    int adts;                                    /* the stream must start as ADTS (AAC converted by the server) */
    unsigned char q[QCAP];                       /* MP3 packets waiting */
    AudioStreamPacketDescription pd[QPKT];
    UInt32 qbytes, qpkts, qused;                 /* qused: already handed to the converter */
    int16_t mono[4096];
    AudioStreamPacketDescription one;
    mp_rgscan scan;                              /* ID3 and LAME loudness tags */
} mp3_dec;

static void on_property(void *ctx, AudioFileStreamID fs, AudioFileStreamPropertyID id, UInt32 *flags)
{
    mp3_dec *d = ctx;
    UInt32 size = sizeof d->in;
    AudioStreamBasicDescription out;
    if (id != kAudioFileStreamProperty_ReadyToProducePackets || d->conv) return;
    if (AudioFileStreamGetProperty(fs, kAudioFileStreamProperty_DataFormat, &size, &d->in)) { d->failed = 1; return; }
    d->channels = d->in.mChannelsPerFrame == 1 ? 1 : 2;
    memset(&out, 0, sizeof out);
    out.mSampleRate = d->in.mSampleRate;
    out.mFormatID = kAudioFormatLinearPCM;
    out.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    out.mChannelsPerFrame = (UInt32)d->channels;
    out.mBitsPerChannel = 16;
    out.mFramesPerPacket = 1;
    out.mBytesPerFrame = out.mBytesPerPacket = 2u * (UInt32)d->channels;
    if (AudioConverterNew(&d->in, &out, &d->conv)) { d->failed = 1; return; }
    /* AAC: the converter needs the configuration data read from the container */
    size = 0;
    if (!AudioFileStreamGetPropertyInfo(fs, kAudioFileStreamProperty_MagicCookieData, &size, NULL) && size) {
        void *cookie = malloc(size);
        if (cookie && !AudioFileStreamGetProperty(fs, kAudioFileStreamProperty_MagicCookieData, &size, cookie))
            AudioConverterSetProperty(d->conv, kAudioConverterDecompressionMagicCookie, size, cookie);
        free(cookie);
    }
}

static void on_packets(void *ctx, UInt32 nbytes, UInt32 npkts, const void *data, AudioStreamPacketDescription *desc)
{
    mp3_dec *d = ctx;
    UInt32 i;
    if (!desc) return;
    for (i = 0; i < npkts; i++) {
        UInt32 len = desc[i].mDataByteSize;
        if (d->qpkts >= QPKT || d->qbytes + len > QCAP) { d->failed = 1; return; }
        memcpy(d->q + d->qbytes, (const char *)data + desc[i].mStartOffset, len);
        d->pd[d->qpkts] = desc[i];
        d->pd[d->qpkts].mStartOffset = d->qbytes;
        d->qpkts++;
        d->qbytes += len;
    }
}

/* hands over one packet at a time: the pointers stay valid until the next read */
static OSStatus input(AudioConverterRef c, UInt32 *n, AudioBufferList *io, AudioStreamPacketDescription **desc, void *ctx)
{
    mp3_dec *d = ctx;
    if (d->qused == d->qpkts) { *n = 0; return d->eof ? noErr : NEED_MORE; }
    d->one = d->pd[d->qused];
    io->mBuffers[0].mData = d->q + d->one.mStartOffset;
    io->mBuffers[0].mDataByteSize = d->one.mDataByteSize;
    io->mBuffers[0].mNumberChannels = d->in.mChannelsPerFrame;
    d->one.mStartOffset = 0;
    if (desc) *desc = &d->one;
    *n = 1;
    d->qused++;
    return noErr;
}

/* reads a block from the network and passes it to the parser */
static void feed(mp3_dec *d)
{
    unsigned char buf[READ_CHUNK];
    size_t n = mp_stream_read(d->s, buf, sizeof buf);
    d->qpkts = d->qused = d->qbytes = 0;
    if (n < sizeof buf) d->eof = 1;
    if (d->adts) {                              /* checked once: something else must not be taken for AAC */
        d->adts = 0;
        if (!mp_fmt_is_adts(buf, n)) { d->failed = 1; return; }
    }
    mp_rgscan_push(&d->scan, buf, n);
    if (n && AudioFileStreamParseBytes(d->fs, (UInt32)n, buf, 0)) d->failed = 1;
}

static void mp3_close(void *v)
{
    mp3_dec *d = v;
    if (d->conv) AudioConverterDispose(d->conv);
    if (d->fs) AudioFileStreamClose(d->fs);
    free(d);
}

static void *open_type(mp_stream *s, int *rate, AudioFileTypeID type, int adts)
{
    mp3_dec *d = calloc(1, sizeof *d);
    if (!d) return NULL;
    d->s = s;
    d->adts = adts;
    mp_rgscan_init(&d->scan);
    if (AudioFileStreamOpen(d, on_property, on_packets, type, &d->fs)) { free(d); return NULL; }
    long long from = s->off;
    while (!d->conv && !d->eof && !d->failed && s->off - from < 16 * 1024 * 1024) feed(d);   /* large ID3 artwork */
    if (!d->conv || d->failed) { mp3_close(d); return NULL; }
    *rate = (int)d->in.mSampleRate;
    return d;
}

static int mp3_read(void *v, int16_t *out, int frames)
{
    mp3_dec *d = v;
    if (frames > 4096) frames = 4096;
    for (;;) {
        AudioBufferList b;
        UInt32 n = (UInt32)frames;
        OSStatus st;
        int i;
        b.mNumberBuffers = 1;
        b.mBuffers[0].mNumberChannels = (UInt32)d->channels;
        b.mBuffers[0].mData = d->channels == 1 ? d->mono : out;
        b.mBuffers[0].mDataByteSize = n * 2u * (UInt32)d->channels;
        st = AudioConverterFillComplexBuffer(d->conv, input, d, &n, &b, NULL);
        if (d->failed || (st != noErr && st != NEED_MORE)) return -1;
        if (n) {
            if (d->channels == 1)
                for (i = 0; i < (int)n; i++) out[2 * i] = out[2 * i + 1] = d->mono[i];
            return (int)n;
        }
        if (st == noErr) return d->s->err ? -1 : 0;
        feed(d);
    }
}

static const mp_rg *mp3_gain(void *v) { return &((mp3_dec *)v)->scan.rg; }

static void *mp3_open(mp_stream *s, int *rate) { return open_type(s, rate, kAudioFileMP3Type, 0); }
static void *aac_open(mp_stream *s, int *rate) { return open_type(s, rate, kAudioFileAAC_ADTSType, 0); }
static void *conv_open(mp_stream *s, int *rate) { return open_type(s, rate, kAudioFileAAC_ADTSType, 1); }
/* M4A: streamed only if the index precedes the data, otherwise opening fails and the server converts */
static void *m4a_open(mp_stream *s, int *rate) { return open_type(s, rate, kAudioFileM4AType, 0); }

const mp_codec mp_codec_mp3 = { mp3_open, mp3_read, mp3_close, NULL, mp3_gain };
const mp_codec mp_codec_aac = { aac_open, mp3_read, mp3_close, NULL, mp3_gain };
const mp_codec mp_codec_aac_conv = { conv_open, mp3_read, mp3_close, NULL, mp3_gain };
const mp_codec mp_codec_m4a = { m4a_open, mp3_read, mp3_close, NULL, mp3_gain };
