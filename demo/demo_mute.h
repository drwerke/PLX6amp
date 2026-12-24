/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Demonstration build only (forced into mp_audio.c): playback advances as usual but nothing is heard. */
#include "mp_player.h"

void mp_demo_render(mp_player *p, int16_t *out, int frames);

#define mp_player_render mp_demo_render
