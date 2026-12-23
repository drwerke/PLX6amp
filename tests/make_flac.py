# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""Creates FLAC samples with the system libFLAC (through ctypes) and the expected 16-bit PCM."""
import array, ctypes, math, random, sys

F = ctypes.CDLL("libFLAC.so.14")
F.FLAC__stream_encoder_new.restype = ctypes.c_void_p
F.FLAC__stream_encoder_init_file.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_void_p, ctypes.c_void_p]
F.FLAC__stream_encoder_process_interleaved.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint]
for n in ("finish", "delete"):
    getattr(F, "FLAC__stream_encoder_" + n).argtypes = [ctypes.c_void_p]
for n in ("channels", "bits_per_sample", "sample_rate"):
    getattr(F, "FLAC__stream_encoder_set_" + n).argtypes = [ctypes.c_void_p, ctypes.c_uint]


def make(path, rate, bits, ch, seconds, seed=1):
    rnd = random.Random(seed)
    top = (1 << (bits - 1)) - 1
    data = array.array("i")
    for i in range(int(rate * seconds)):
        for c in range(ch):
            v = 0.5 * math.sin(2 * math.pi * (440 + 110 * c) * i / rate) + rnd.uniform(-0.01, 0.01)
            x = int(v * top)
            if -512 < x < 512:          # no zeros: this is how the test tells inserted silence apart
                x = 700
            data.append(x)
    e = F.FLAC__stream_encoder_new()
    F.FLAC__stream_encoder_set_channels(e, ch)
    F.FLAC__stream_encoder_set_bits_per_sample(e, bits)
    F.FLAC__stream_encoder_set_sample_rate(e, rate)
    assert F.FLAC__stream_encoder_init_file(e, path.encode(), None, None) == 0
    addr, _ = data.buffer_info()
    assert F.FLAC__stream_encoder_process_interleaved(e, addr, len(data) // ch)
    assert F.FLAC__stream_encoder_finish(e)
    F.FLAC__stream_encoder_delete(e)
    out = array.array("h")
    for i in range(0, len(data), ch):
        l, r = data[i], data[i + (1 if ch > 1 else 0)]
        out.append(l >> (bits - 16))
        out.append(r >> (bits - 16))
    return out.tobytes()
