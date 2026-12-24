/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_ios.h"
#include <AudioUnit/AudioUnit.h>
#include <string.h>

static AudioUnit unit;

static OSStatus render(void *ctx, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus,
                       UInt32 frames, AudioBufferList *io)
{
    mp_player_render(ctx, io->mBuffers[0].mData, (int)frames);
    return noErr;
}

int mp_audio_start(mp_player *p)
{
    AudioComponentDescription d = { kAudioUnitType_Output, kAudioUnitSubType_RemoteIO, kAudioUnitManufacturer_Apple, 0, 0 };
    AudioStreamBasicDescription f;
    AURenderCallbackStruct cb = { render, p };
    UInt32 slice = 4096;           /* with the screen locked iOS asks for large blocks */
    OSStatus st;
    mp_audio_stop();
    mp_player_clock_reset(p);
    memset(&f, 0, sizeof f);
    f.mSampleRate = MP_RATE;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    f.mChannelsPerFrame = 2;
    f.mBitsPerChannel = 16;
    f.mFramesPerPacket = 1;
    f.mBytesPerFrame = f.mBytesPerPacket = 4;
    st = AudioComponentInstanceNew(AudioComponentFindNext(NULL, &d), &unit);
    if (st) { unit = NULL; return (int)st; }
    st = AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &slice, sizeof slice);
    if (!st) st = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f);
    if (!st) st = AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof cb);
    if (!st) st = AudioUnitInitialize(unit);
    if (!st) st = AudioOutputUnitStart(unit);
    if (st) mp_audio_stop();
    return (int)st;
}

void mp_audio_stop(void)
{
    if (!unit) return;
    AudioOutputUnitStop(unit);      /* once it returns, the callback is no longer running */
    AudioUnitUninitialize(unit);
    AudioComponentInstanceDispose(unit);
    unit = NULL;
}
