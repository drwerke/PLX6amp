/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* One attempt of the connection choice: GET /identity, without any token. Nothing is logged here. */
#ifndef MP_PROBE_H
#define MP_PROBE_H
#include "mp_net.h"
#include "mp_race.h"

/* base: scheme://host:port. machine: identifier the server must answer with; NULL = any (address typed by hand).
 * headers must not carry the token. */
mp_probe_result mp_probe_identity(const mp_net_cfg *cfg, const char *base, const char *headers, const char *machine,
                                  int timeout_ms, int *cancel);
#endif
