/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* iOS-only parts: MP3 and AAC decoding (AudioFileStream + AudioConverter) and RemoteIO output. */
#ifndef MP_IOS_H
#define MP_IOS_H
#include "mp_player.h"
extern const mp_codec mp_codec_mp3, mp_codec_aac, mp_codec_m4a;
extern const mp_codec mp_codec_aac_conv;    /* AAC converted by the server: refuses what does not start as ADTS */
int mp_audio_start(mp_player *p);   /* 0 = ok, otherwise OSStatus */
void mp_audio_stop(void);
#endif
