# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""Host tests of the offline downloads: fake server + t_dl.  Usage: dl.py PROGRAM TEMP_DIR"""
import os, shutil, socketserver, subprocess, sys, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import make_flac

BIN, TMP = sys.argv[1], sys.argv[2]
shutil.rmtree(TMP, ignore_errors=True)
os.makedirs(TMP)
BODY = bytes((i * 7 + i // 251) & 255 for i in range(300000))
FRAME = b"\xff\xfb\x90\x64" + b"\x55" * 413                  # MPEG1 layer III, 128 kbit/s, 44.1 kHz
MP3 = b"ID3\x03\x00\x00\x00\x00\x00\x0a" + b"\0" * 10 + FRAME * 200
seen = {}


def vorbis(comments):
    b = (4).to_bytes(4, "little") + b"test" + len(comments).to_bytes(4, "little")
    for c in comments:
        b += len(c).to_bytes(4, "little") + c.encode()
    return b


def block(kind, data, last=False):
    return bytes([kind | (128 if last else 0)]) + len(data).to_bytes(3, "big") + data


def id3(frames):
    body = b""
    for name, value in frames:
        t = b"\0" + name.encode() + b"\0" + value.encode()
        body += b"TXXX" + len(t).to_bytes(4, "big") + b"\0\0" + t
    n = len(body)
    return b"ID3\x03\x00\x00" + bytes((n >> s) & 127 for s in (21, 14, 7, 0)) + body


TAG_FLAC = b"fLaC" + block(0, b"\0" * 34) + block(4, vorbis(["REPLAYGAIN_TRACK_GAIN=-7.25 dB",
                                                           "REPLAYGAIN_TRACK_PEAK=0.5"]), True) + b"\0" * 1000
TAG_MP3 = id3([("REPLAYGAIN_TRACK_GAIN", "-4.50 dB")]) + FRAME * 200
# ADTS, AAC LC 44.1 kHz stereo: 224 frames of 371 bytes = 5.2 s
ADTS = (b"\xff\xf1\x50\x80\x2e\x7f\xfc" + b"\x55" * 364) * 224


class H(socketserver.BaseRequestHandler):
    def handle(self):
        s = self.request
        try:
            req = b""
            while b"\r\n\r\n" not in req:
                d = s.recv(4096)
                if not d:
                    return
                req += d
            lines = req.decode().split("\r\n")
            path = lines[0].split()[1]
            rng = 0
            for l in lines:
                if l.lower().startswith("range: bytes="):
                    rng = int(l.split("=")[1].split("-")[0])
            seen[path] = seen.get(path, 0) + 1
            self.asked_aac = "aac=1" in path
            self.reply(s, path.split("/")[1].split("?")[0], rng, seen[path])
        except OSError:
            pass

    def reply(self, s, kind, rng, times):
        def head(extra, status="200 OK"):
            s.sendall(("HTTP/1.1 %s\r\n%sConnection: close\r\n\r\n" % (status, extra)).encode())

        def body(data, start=0, status=None):
            head("Content-Length: %d\r\n" % (len(data) - start), status or ("206 Partial Content" if start else "200 OK"))
            s.sendall(data[start:])

        def chunked(data, end=True):
            head("Transfer-Encoding: chunked\r\n")
            for p in range(0, len(data), 5000):
                c = data[p:p + 5000]
                s.sendall(b"%x\r\n" % len(c) + c + b"\r\n")
            if end:
                s.sendall(b"0\r\n\r\n")

        if kind == "tagflac":
            body(TAG_FLAC, rng)
        elif kind == "tagmp3":
            body(TAG_MP3, rng)
        elif kind == "mp3file":
            chunked(TAG_MP3)
        elif kind == "file":
            body(BODY, rng)
        elif kind in ("drop", "norange") and times == 1:
            head("Content-Length: %d\r\n" % len(BODY))
            s.sendall(BODY[:100000])
        elif kind == "drop":
            if rng != 100000:                      # the test fails if the resume does not ask for the rest
                head("Content-Length: 0\r\n", "500 No Range")
            else:
                body(BODY, rng)
        elif kind == "norange":
            body(BODY)
        elif kind == "size":
            body(BODY[:5000])
        elif kind == "busy":
            if times < 7:
                head("Content-Length: 0\r\n", "503 Busy")
            else:
                body(BODY, rng)
        elif kind == "chunked":
            chunked(BODY)
        elif kind == "close":
            head("")
            s.sendall(BODY)
        elif kind == "slow":
            head("Content-Length: %d\r\n" % (len(BODY) - rng), "206 Partial Content" if rng else "200 OK")
            for p in range(rng, len(BODY), 20000):
                s.sendall(BODY[p:p + 20000])
                time.sleep(0.15)
        elif kind == "conv":
            chunked(MP3)
        elif kind == "convcut":
            chunked(MP3, end=False)
        elif kind == "convshort":
            chunked(MP3)
        elif kind == "convframe":
            chunked(MP3[:-100])
        elif kind == "convonce":
            chunked(MP3[:40000] if times == 1 else MP3, end=times > 1)
        elif kind.startswith("aac"):
            self.aac(kind, self.asked_aac, times, head, chunked)
        elif kind == "convclose":
            head("")
            s.sendall(MP3)
        else:
            head("Content-Length: 0\r\n", "404 Not Found")


    # downloads asked in AAC: the query says which format the attempt asks for
    def aac(self, kind, asked, times, head, chunked):
        if kind == "aacbad":
            chunked(b"<html>no</html>")
        elif not asked or kind in ("aacmp3", "aacdecided"):
            chunked(MP3)
        elif kind == "aacok":
            chunked(ADTS)
        elif kind == "aacrefuse":
            head("Content-Length: 0\r\n", "400 Bad Request")
        elif kind == "aacerror":
            head("Content-Length: 0\r\n", "500 Internal Server Error")
        elif kind == "aacempty":
            chunked(b"")
        elif kind == "aacjunk":
            chunked(b"this is not audio " * 500)
        elif kind == "aacframe":
            chunked(ADTS[:-100])
        elif kind == "aacshort":
            chunked(ADTS[:371 * 100])
        elif kind == "aaccut":
            chunked(ADTS[:40000], end=False)
        elif kind == "aaconce":
            chunked(ADTS[:40000] if times == 1 else ADTS, end=times > 1)
        elif kind == "aacbusy" and times < 3:
            head("Content-Length: 0\r\n", "503 Busy")
        elif kind == "aacbusy":
            chunked(ADTS)
        elif kind == "aacslow":
            head("Transfer-Encoding: chunked\r\n")
            for p in range(0, len(ADTS), 4000):
                c = ADTS[p:p + 4000]
                self.request.sendall(b"%x\r\n" % len(c) + c + b"\r\n")
                time.sleep(0.05)
            self.request.sendall(b"0\r\n\r\n")
        else:
            head("Content-Length: 0\r\n", "404 Not Found")


class Srv(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True

    def handle_error(self, request, client_address):
        pass


srv = Srv(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
flac = os.path.join(TMP, "a.flac")
make_flac.make(flac, 44100, 16, 2, 2.0, 1)
# the same audio with a track gain: a Vorbis comment block right after STREAMINFO
data = open(flac, "rb").read()
tagged = os.path.join(TMP, "tagged.flac")
head = 8 + int.from_bytes(data[5:8], "big")
open(tagged, "wb").write(data[:4] + bytes([data[4] & 127]) + data[5:head]
                         + block(4, vorbis(["REPLAYGAIN_TRACK_GAIN=-12.00 dB"]), bool(data[4] & 128)) + data[head:])
r = subprocess.run([BIN, "http://127.0.0.1:%d" % srv.server_address[1], "/nonexistent", os.path.join(TMP, "work"), flac, tagged],
                   capture_output=True, text=True, timeout=240)
print(r.stdout, end="")
if r.returncode or "ERROR: " in r.stderr or "runtime error" in r.stderr:
    print(r.stderr[-6000:])
    sys.exit(1)
