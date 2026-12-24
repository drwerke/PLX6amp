# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""FLAC files for the seek tests: loudness (hence compression) changing along the track, SEEKTABLE and block size
of choice (libFLAC through ctypes), plus a tiny verbatim encoder for variable block sizes."""
import array, ctypes, math, random, struct

F = ctypes.CDLL("libFLAC.so.14")
F.FLAC__stream_encoder_new.restype = ctypes.c_void_p
F.FLAC__stream_encoder_init_file.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_void_p, ctypes.c_void_p]
F.FLAC__stream_encoder_process_interleaved.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint]
F.FLAC__stream_encoder_set_metadata.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint]
for n in ("finish", "delete"):
    getattr(F, "FLAC__stream_encoder_" + n).argtypes = [ctypes.c_void_p]
for n in ("channels", "bits_per_sample", "sample_rate", "blocksize", "compression_level"):
    getattr(F, "FLAC__stream_encoder_set_" + n).argtypes = [ctypes.c_void_p, ctypes.c_uint]
F.FLAC__metadata_object_new.restype = ctypes.c_void_p
F.FLAC__metadata_object_new.argtypes = [ctypes.c_int]
F.FLAC__metadata_object_seektable_template_append_spaced_points_by_samples.argtypes = [
    ctypes.c_void_p, ctypes.c_uint, ctypes.c_uint64]


def noise(rnd, rate, bits, ch, level):
    """one second: a tone plus noise on `level` (0..1) of the bits; level sets the compression ratio"""
    top = (1 << (bits - 1)) - 1
    amp = max(1, int(2 ** (level * (bits - 2))))
    wave = [int(0.2 * top * math.sin(2 * math.pi * 441 * i / rate)) for i in range(100)]
    raw = array.array("H", rnd.randbytes(2 * rate * ch))
    shift = max(0, bits - 18)
    return array.array("i", [wave[(i // ch) % 100] + (((raw[i] << 8) >> max(0, 24 - amp.bit_length())) if amp else 0)
                             - (amp >> 1) + (raw[i] & ((1 << shift) - 1)) for i in range(rate * ch)])


def make(path, rate=44100, bits=16, ch=2, seconds=60, levels=(0.5,), blocksize=4096, table=0, seed=1):
    """levels: loudness of equal consecutive parts of the track; table: seconds between seek points (0 = none)"""
    rnd = random.Random(seed)
    cache = {}
    e = F.FLAC__stream_encoder_new()
    F.FLAC__stream_encoder_set_channels(e, ch)
    F.FLAC__stream_encoder_set_bits_per_sample(e, bits)
    F.FLAC__stream_encoder_set_sample_rate(e, rate)
    F.FLAC__stream_encoder_set_compression_level(e, 2)
    F.FLAC__stream_encoder_set_blocksize(e, blocksize)
    total = int(rate * seconds)
    if table:
        m = F.FLAC__metadata_object_new(3)
        F.FLAC__metadata_object_seektable_template_append_spaced_points_by_samples(m, int(rate * table), total)
        blocks = (ctypes.c_void_p * 1)(m)
        F.FLAC__stream_encoder_set_metadata(e, blocks, 1)
    assert F.FLAC__stream_encoder_init_file(e, path.encode(), None, None) == 0
    done = 0
    while done < total:
        level = levels[done * len(levels) // total]
        k = (level, rnd.randrange(3))
        if k not in cache:
            cache[k] = noise(rnd, rate, bits, ch, level)
        n = min(rate, total - done)
        addr, _ = cache[k].buffer_info()
        assert F.FLAC__stream_encoder_process_interleaved(e, addr, n)
        done += n
    assert F.FLAC__stream_encoder_finish(e)
    F.FLAC__stream_encoder_delete(e)
    return open(path, "rb").read()


def blocks(data):
    """metadata blocks [(type, body)] and the offset of the first frame"""
    at, out = 4, []
    while True:
        kind, n = data[at] & 127, int.from_bytes(data[at + 1:at + 4], "big")
        out.append((kind, data[at + 4:at + 4 + n]))
        at += 4 + n
        if data[at - n - 4] & 128:
            return out, at


def rebuild(meta, audio):
    out = b"fLaC"
    for i, (kind, body) in enumerate(meta):
        out += bytes([kind | (128 if i == len(meta) - 1 else 0)]) + len(body).to_bytes(3, "big") + body
    return out + audio


def padded(data, n):
    meta, first = blocks(data)
    return rebuild(meta + [(1, bytes(n))], data[first:])


def bad_table(data, how):
    """'zero': all offsets 0; 'wrong': offsets that grow but point elsewhere"""
    meta, first = blocks(data)
    for j, (kind, body) in enumerate(meta):
        if kind == 3:
            pts = [list(struct.unpack(">QQH", body[i:i + 18])) for i in range(0, len(body), 18)]
            for k, p in enumerate(pts):
                if how == "zero":
                    p[1] = 0
                else:
                    p[1] = int((len(data) - first) * ((k / len(pts)) ** 2))
            meta[j] = (kind, b"".join(struct.pack(">QQH", *p) for p in pts))
    return rebuild(meta, data[first:])


def _table(poly, width):
    out = []
    for i in range(256):
        c = i << (width - 8)
        for _ in range(8):
            c = ((c << 1) ^ poly if c >> (width - 1) else c << 1) & ((1 << width) - 1)
        out.append(c)
    return out


T8, T16 = _table(0x07, 8), _table(0x8005, 16)


def crc8(d):
    c = 0
    for b in d:
        c = T8[c ^ b]
    return c


def crc16(d):
    c = 0
    for b in d:
        c = ((c << 8) & 0xFFFF) ^ T16[(c >> 8) ^ b]
    return c


def utf8(v):
    if v < 128:
        return bytes([v])
    n = 2
    while v >= 1 << (5 * n + 1):
        n += 1
    out = [(0xFF << (8 - n)) & 0xFF | v >> (6 * (n - 1))]
    out += [0x80 | (v >> (6 * i)) & 63 for i in range(n - 2, -1, -1)]
    return bytes(out)


def header(sample, n):
    """frame header of a variable block size stream: 16-bit stereo, rate from STREAMINFO"""
    h = b"\xff\xf9\x70\x18" + utf8(sample) + (n - 1).to_bytes(2, "big")
    return h + bytes([crc8(h)])


def make_variable(path, rate=44100, seconds=12, seed=5, decoys=True):
    """16-bit stereo, verbatim subframes, block sizes from 192 to 4608. decoys: the audio contains byte strings that
    look exactly like frame headers, with a right CRC-8 and plausible sample numbers"""
    rnd = random.Random(seed)
    total, done, audio, sizes = rate * seconds, 0, [], []
    while done < total:
        n = min(total - done, rnd.choice((192, 576, 1152, 4096, 4608, rnd.randrange(16, 4608))))
        chans = [bytearray(rnd.randbytes(2 * n)), bytearray(rnd.randbytes(2 * n))]
        if decoys and n > 64 and rnd.random() < 0.5:
            fake = header(rnd.randrange(total), rnd.choice((192, 1152, 4096)))
            at = rnd.randrange(0, 2 * n - len(fake))
            chans[rnd.randrange(2)][at:at + len(fake)] = fake
        f = header(done, n) + b"\x02" + bytes(chans[0]) + b"\x02" + bytes(chans[1])
        audio.append(f + crc16(f).to_bytes(2, "big"))
        done += n
    info = struct.pack(">HH", 16, 4608) + bytes(6) + ((rate << 44) | (1 << 41) | (15 << 36) | total).to_bytes(8, "big")
    data = rebuild([(0, info + bytes(16))], b"".join(audio))
    open(path, "wb").write(data)
    return data
