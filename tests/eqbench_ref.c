/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* The C version of the equaliser under other names, to compare with the NEON one in the same program. */
#define MP_EQ_NO_NEON
#undef MP_EQ_NEON_EMU
#define mp_eq_freq ref_eq_freq
#define mp_eq_response ref_eq_response
#define mp_eq_design ref_eq_design
#define mp_eq_init ref_eq_init
#define mp_eq_publish ref_eq_publish
#define mp_eq_reset ref_eq_reset
#define mp_eq_process ref_eq_process
#include "../src/mp_eq.c"
