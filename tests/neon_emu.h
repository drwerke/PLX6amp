/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* The few NEON intrinsics used by src/mp_eq.c, in plain C with the semantics of the ARM instructions, so that the same
 * source runs on a computer under ASan/UBSan. Sums and products wrap (unsigned arithmetic), narrowing truncates unless
 * it says "q", the rounding shift is computed without overflow. Loads and stores go through memcpy: element
 * alignment is enough, as with vld1/vst1 without alignment hints. */
#ifndef NEON_EMU_H
#define NEON_EMU_H
#include <stdint.h>
#include <string.h>

typedef struct { int16_t v[4]; } int16x4_t;
typedef struct { int16_t v[8]; } int16x8_t;
typedef struct { int32_t v[2]; } int32x2_t;
typedef struct { int32_t v[4]; } int32x4_t;
typedef struct { int64_t v[2]; } int64x2_t;

#define EMU(n) for (int i = 0; i < (n); i++)

static inline int16x8_t vld1q_s16(const int16_t *p) { int16x8_t r; memcpy(&r, p, sizeof r); return r; }
static inline int32x2_t vld1_s32(const int32_t *p) { int32x2_t r; memcpy(&r, p, sizeof r); return r; }
static inline int32x4_t vld1q_s32(const int32_t *p) { int32x4_t r; memcpy(&r, p, sizeof r); return r; }
static inline void vst1_s32(int32_t *p, int32x2_t a) { memcpy(p, &a, sizeof a); }
static inline void vst1q_s16(int16_t *p, int16x8_t a) { memcpy(p, &a, sizeof a); }
static inline void vst1_lane_s32(int32_t *p, int32x2_t a, int n) { memcpy(p, &a.v[n], sizeof *p); }

static inline int32x2_t vdup_n_s32(int32_t x) { int32x2_t r = { { x, x } }; return r; }
static inline int32x4_t vdupq_n_s32(int32_t x) { int32x4_t r = { { x, x, x, x } }; return r; }
static inline int64x2_t vdupq_n_s64(int64_t x) { int64x2_t r = { { x, x } }; return r; }
static inline int32x2_t vset_lane_s32(int32_t x, int32x2_t a, int n) { a.v[n] = x; return a; }
static inline int32_t vget_lane_s32(int32x2_t a, int n) { return a.v[n]; }
static inline int32x2_t vget_low_s32(int32x4_t a) { int32x2_t r = { { a.v[0], a.v[1] } }; return r; }
static inline int32x2_t vget_high_s32(int32x4_t a) { int32x2_t r = { { a.v[2], a.v[3] } }; return r; }
static inline int16x4_t vget_low_s16(int16x8_t a) { int16x4_t r; EMU(4) r.v[i] = a.v[i]; return r; }
static inline int16x4_t vget_high_s16(int16x8_t a) { int16x4_t r; EMU(4) r.v[i] = a.v[i + 4]; return r; }
static inline int16x8_t vcombine_s16(int16x4_t a, int16x4_t b) { int16x8_t r; EMU(4) { r.v[i] = a.v[i]; r.v[i + 4] = b.v[i]; } return r; }

static inline int32x4_t vmovl_s16(int16x4_t a) { int32x4_t r; EMU(4) r.v[i] = a.v[i]; return r; }
static inline int64x2_t vmovl_s32(int32x2_t a) { int64x2_t r; EMU(2) r.v[i] = a.v[i]; return r; }
static inline int16x4_t vmovn_s32(int32x4_t a) { int16x4_t r; EMU(4) r.v[i] = (int16_t)(uint16_t)a.v[i]; return r; }
static inline int32x2_t vmovn_s64(int64x2_t a) { int32x2_t r; EMU(2) r.v[i] = (int32_t)(uint32_t)a.v[i]; return r; }

static inline int64x2_t vmull_s32(int32x2_t a, int32x2_t b) { int64x2_t r; EMU(2) r.v[i] = (int64_t)a.v[i] * b.v[i]; return r; }
static inline int64x2_t vmull_lane_s32(int32x2_t a, int32x2_t b, int n) { int64x2_t r; EMU(2) r.v[i] = (int64_t)a.v[i] * b.v[n]; return r; }
static inline int64x2_t vaddq_s64(int64x2_t a, int64x2_t b) { EMU(2) a.v[i] = (int64_t)((uint64_t)a.v[i] + (uint64_t)b.v[i]); return a; }
static inline int64x2_t vandq_s64(int64x2_t a, int64x2_t b) { EMU(2) a.v[i] &= b.v[i]; return a; }
static inline int64x2_t vmlal_lane_s32(int64x2_t acc, int32x2_t a, int32x2_t b, int n) { return vaddq_s64(acc, vmull_lane_s32(a, b, n)); }
static inline int64x2_t vmlsl_lane_s32(int64x2_t acc, int32x2_t a, int32x2_t b, int n)
{
    EMU(2) acc.v[i] = (int64_t)((uint64_t)acc.v[i] - (uint64_t)((int64_t)a.v[i] * b.v[n]));
    return acc;
}

/* >> of a negative value is arithmetic with the compilers used here */
static inline int32x2_t vshrn_n_s64(int64x2_t a, int n) { int32x2_t r; EMU(2) r.v[i] = (int32_t)(uint32_t)(a.v[i] >> n); return r; }
static inline int32x2_t vqshrn_n_s64(int64x2_t a, int n)
{
    int32x2_t r;
    EMU(2) { int64_t x = a.v[i] >> n; r.v[i] = x > INT32_MAX ? INT32_MAX : x < INT32_MIN ? INT32_MIN : (int32_t)x; }
    return r;
}
static inline int32x4_t vrshrq_n_s32(int32x4_t a, int n) { EMU(4) a.v[i] = (int32_t)(((int64_t)a.v[i] + ((int64_t)1 << (n - 1))) >> n); return a; }
static inline int32x4_t vabsq_s32(int32x4_t a) { EMU(4) if (a.v[i] < 0) a.v[i] = (int32_t)(0u - (uint32_t)a.v[i]); return a; }
static inline int32x4_t vmaxq_s32(int32x4_t a, int32x4_t b) { EMU(4) if (b.v[i] > a.v[i]) a.v[i] = b.v[i]; return a; }
static inline int32x2_t vmax_s32(int32x2_t a, int32x2_t b) { EMU(2) if (b.v[i] > a.v[i]) a.v[i] = b.v[i]; return a; }
static inline int32x2_t vpmax_s32(int32x2_t a, int32x2_t b)
{
    int32x2_t r = { { a.v[0] > a.v[1] ? a.v[0] : a.v[1], b.v[0] > b.v[1] ? b.v[0] : b.v[1] } };
    return r;
}

#undef EMU
#endif
