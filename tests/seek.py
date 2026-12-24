# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""Seeking in streamed FLAC: keep-alive HTTPS server that counts requests and connections and can simulate latency,
+ t_seek.  Usage: seek.py PROGRAM TEMP_DIR [bench]     (bench: only print the figures, long files, latency)"""
import os, random, socketserver, ssl, subprocess, sys, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import make_seek

BIN, TMP = sys.argv[1], sys.argv[2]
BENCH = "bench" in sys.argv[3:]
os.makedirs(TMP, exist_ok=True)
FILES = {}
COUNT = {"conn": 0, "req": 0}
RTT = [0.0, 0.0, 0.0]          # per request, extra per new connection, seconds per byte
LOG = []                       # (mode, start, end) of each request


class H(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            COUNT["conn"] += 1
            time.sleep(RTT[1])
            s = self.server.tls.wrap_socket(self.request, server_side=True)
            req = b""
            while True:
                while b"\r\n\r\n" not in req:
                    d = s.recv(4096)
                    if not d:
                        return
                    req += d
                one, _, req = req.partition(b"\r\n\r\n")
                lines = one.decode().split("\r\n")
                path = lines[0].split()[1]
                start, end, ranged = 0, None, False
                for l in lines:
                    if l.lower().startswith("range: bytes="):
                        a, _, b = l.split("=")[1].partition("-")
                        start, end, ranged = int(a), int(b) if b else None, True
                COUNT["req"] += 1
                time.sleep(RTT[0])
                if not self.reply(s, path, start, end, ranged):
                    return
        except (OSError, ValueError):
            pass

    def reply(self, s, path, start, end, ranged):
        mode, _, name = path.strip("/").partition("/")
        body = FILES[name]
        # a search read: a bounded Range that does not begin the file
        probe = ranged and end is not None and start > 0
        LOG.append((mode, start if ranged else None, end))
        first = sum(1 for m, a, b in LOG if m == mode and b is not None and a) == 1
        if mode == "norange" or (mode == "openonly" and end is not None):
            start, end, ranged = 0, None, False
        end = len(body) - 1 if end is None else min(end, len(body) - 1)
        extra = 'ETag: "%s%s"\r\n' % (name, "-new" if mode == "changed" and probe else "")
        status = "200 OK"
        if ranged:
            status = "206 Partial Content"
            extra += "Content-Range: bytes %d-%d/%d\r\n" % (start, end, len(body))
        data = body[start:end + 1]
        s.sendall(("HTTP/1.1 %s\r\nContent-Length: %d\r\n%s\r\n" % (status, len(data), extra)).encode())
        if (mode == "drop" and probe and first) or (mode == "down" and probe) or (mode == "drophead" and ranged and
                start == 0) or (mode == "droprest" and ranged and end == len(body) - 1 and len(LOG) < 4):
            s.sendall(data[:len(data) // 2])
            return False
        if mode == "stall" and probe:
            s.sendall(data[:1000])
            time.sleep(3)
            return False
        for p in range(0, len(data), 16384):
            s.sendall(data[p:p + 16384])
            if RTT[2]:
                time.sleep(RTT[2] * min(16384, len(data) - p))
        return True


class Srv(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True

    def handle_error(self, request, client_address):
        pass


cert, key = os.path.join(TMP, "s.pem"), os.path.join(TMP, "s.key")
subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "2",
                "-subj", "/CN=test", "-addext", "subjectAltName=IP:127.0.0.1"], check=True, capture_output=True)
srv = Srv(("127.0.0.1", 0), H)
srv.tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
srv.tls.load_cert_chain(cert, key)
threading.Thread(target=srv.serve_forever, daemon=True).start()
BASE = "https://127.0.0.1:%d" % srv.server_address[1]


class Prog:
    def __init__(self, url, mode, *extra):
        self.out = os.path.join(TMP, "out.raw")
        self.p = subprocess.Popen([BIN, url, cert, self.out, mode] + list(extra), stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.at = 0

    def seek(self, ms):
        c, r = COUNT["conn"], COUNT["req"]
        self.p.stdin.write("%s\n" % ms)
        self.p.stdin.flush()
        line = self.p.stdout.readline()
        if not line:
            raise SystemExit("program died:\n" + self.p.stderr.read()[-4000:])
        v = dict(t.split("=", 1) for t in line.split())
        v = {k: float(x) for k, x in v.items()}
        v["conn"], v["sreq"] = COUNT["conn"] - c, COUNT["req"] - r
        with open(self.out, "rb") as f:
            f.seek(self.at)
            v["pcm"] = f.read()
        self.at += len(v["pcm"])
        return v

    def close(self):
        out, err = self.p.communicate("", timeout=60)
        if self.p.returncode or "ERROR: " in err or "runtime error" in err:
            raise SystemExit("program failed:\n" + err[-4000:])
        return dict(t.split("=", 1) for t in out.split())


def bench():
    FILES.clear()
    for name, kw in (("ratio 0.34", dict(levels=(0.25,))), ("ratio 0.63", dict(levels=(0.6,))),
                     ("ratio 0.92", dict(levels=(0.93,))), ("variable", dict(levels=(0.1, 0.5, 0.95))),
                     ("variable+table", dict(levels=(0.1, 0.5, 0.95), table=10))):
        FILES[name.replace(" ", "_")] = make_seek.make(os.path.join(TMP, "b.flac"), seconds=240, **kw)
    RTT[:] = [0.04, 0.06, 1 / 2.5e6]       # 40 ms per request, 60 ms per new connection, 2.5 MB/s
    print("file             position  requests  connections     KB     ms")
    for name in list(FILES):
        total = [0, 0, 0, 0]
        for ms in (5000, 60000, 120000, 180000, 237000):
            p = Prog(BASE + "/f/" + name, "fresh")
            v = p.seek(ms)
            p.close()
            row = [v["sreq"], v["conn"], v["kb"], v["ms"]]
            total = [a + b for a, b in zip(total, row)]
            print("%-16s %7ds %9d %12d %6d %6d%s" % (name, ms // 1000, *row, "" if v["ok"] else "  FAILED"))
        print("%-16s %8s %9.1f %12.1f %6d %6d" % (name, "average", *[x / 5 for x in total]))


fails = 0


def check(name, cond, info=""):
    global fails
    print(("ok    " if cond else "FAIL  ") + name + ("" if cond else "  " + str(info)))
    fails += not cond


def truth(path):
    """the whole file decoded from the start by dr_flac, as 4-byte stereo samples"""
    p = Prog("file:" + path, "fresh")
    pcm = p.seek("all")["pcm"]
    p.close()
    return pcm


def right(v, pcm, ms, rate):
    at = min(ms * rate // 1000, len(pcm) // 4 - 1) * 4
    return v["ok"] == 1 and len(v["pcm"]) > 0 and v["pcm"] == pcm[at:at + len(v["pcm"])] and \
        v["n"] == min(6000, (len(pcm) - at) // 4)


def positions(total_ms, n, seed):
    rnd = random.Random(seed)
    out = [1, 0, total_ms - 1, 10 ** 9, total_ms - 80, total_ms // 2, total_ms // 2 + 3, total_ms // 2 - 3, 20, 1]
    while len(out) < n:
        ms = rnd.randrange(total_ms)
        out += [ms] if rnd.random() < 0.7 else [ms, ms + rnd.randrange(400), max(0, ms - rnd.randrange(400))]
    return out


def run(mode, name, pcm, rate, seeks, how="keep", local=None, info=""):
    """seeks in the streamed file, compared with the whole decoding (and dr_flac seeking in the local file)"""
    p = Prog(BASE + "/%s/%s" % (mode, name), how)
    q = Prog("file:" + local, "keep") if local else None
    bad, most, reqs, kb = [], 0, 0, 0
    for ms in seeks:
        v = p.seek(ms)
        if not right(v, pcm, ms, rate) or (q and q.seek(ms)["pcm"] != v["pcm"]):
            bad.append((ms, v["ok"], v["err"], v["n"]))
        most, reqs, kb = max(most, v["req"]), reqs + v["req"], kb + v["kb"]
    end = p.close()
    if q:
        q.close()
    return bad, most, reqs / len(seeks), kb / len(seeks), end


def test():
    specs = {                     # name: (arguments of make_seek.make, seeks)
        "vbr": (dict(seconds=30, levels=(0.1, 0.5, 0.95)), 150),
        "table": (dict(seconds=30, levels=(0.95, 0.2, 0.6), table=2), 60),
        "hires": (dict(rate=96000, bits=24, seconds=12, levels=(0.2, 0.9)), 50),
        "mono48": (dict(rate=48000, ch=1, seconds=25, levels=(0.7, 0.1)), 50),
        "small": (dict(seconds=0.7), 20),
    }
    made = {}
    for name, (kw, n) in specs.items():
        path = os.path.join(TMP, name + ".flac")
        FILES[name] = make_seek.make(path, **kw)
        made[name] = (path, kw.get("rate", 44100), int(kw["seconds"] * 1000), n)
    table = FILES["table"]
    for name, data in (("zerotable", make_seek.bad_table(table, "zero")),
                       ("wrongtable", make_seek.bad_table(table, "wrong")),
                       ("artwork", make_seek.padded(FILES["vbr"], 700 * 1024)),
                       ("variable", make_seek.make_variable(os.path.join(TMP, "variable.flac"), seconds=10))):
        path = os.path.join(TMP, name + ".flac")
        open(path, "wb").write(data)
        FILES[name] = data
        made[name] = (path, 44100, 10000 if name == "variable" else 30000, 60)
    pcms = {}
    for name, (path, rate, total, n) in made.items():
        pcm = pcms[name] = truth(path)
        bad, most, reqs, kb, end = run("f", name, pcm, rate, positions(total, n, n),
                                      local=None if name == "variable" else path)    # decoys upset dr_flac's own search
        check("%s: %d seeks exact (requests %.1f, at most %d; %d KB)" % (name, n, reqs, most, kb),
              not bad and len(pcm) >= total * rate // 1000 * 4 - 4 and reqs <= 4 and most <= 9 and kb < 1200,
              (bad[:5], most, reqs, kb))
        check("%s: no memory left behind" % name, int(end.get("heap_growth", 0)) < 64 * 1024, end)
    path, rate, total, _ = made["vbr"]
    pcm = pcms["vbr"]
    some = positions(total, 24, 3)
    bad, most, reqs, kb, end = run("f", "vbr", pcm, rate, some * 2, "fresh")
    check("opened anew for every seek (requests %.1f, at most %d)" % (reqs, most), not bad and most <= 8, bad[:5])
    check("opened anew: no memory left behind", int(end.get("heap_growth", 0)) < 64 * 1024, end)

    # one connection from the opening to the sound, and reading on to the end continues with one more request
    del LOG[:]
    p = Prog(BASE + "/f/vbr", "fresh")
    c = COUNT["conn"]
    v = p.seek(20000)
    check("one connection for a seek", COUNT["conn"] - c == 1 and right(v, pcm, 20000, rate), (COUNT["conn"] - c, v["req"]))
    p.close()

    bad = []
    for mode, ms in (("f", 12000), ("f", 29900), ("droprest", 15000)):
        del LOG[:]
        big = subprocess.run([BIN.replace("seek_test", "seek_test_all"), BASE + "/%s/vbr" % mode, cert,
                              os.path.join(TMP, "tail.raw"), "fresh"], input="%d\n" % ms, capture_output=True,
                             text=True, timeout=60)
        got = open(os.path.join(TMP, "tail.raw"), "rb").read()
        if big.returncode or got != pcm[ms * rate // 1000 * 4:]:
            bad.append((mode, ms, big.stdout, big.stderr[-800:], len(got)))
    check("from a seek to the end: all the audio, also when the connection drops", not bad, bad)

    for mode, what in (("openonly", "bounded Range ignored"), ("changed", "file changed between reads"),
                       ("drophead", "drop while reading the beginning")):
        bad = run(mode, "vbr", pcm, rate, some[:8], "fresh")[0]
        check(what + ": the ordinary way, same audio", not bad, bad[:5])
    del LOG[:]
    bad = run("drop", "vbr", pcm, rate, [17000], "fresh")[0]
    check("drop during a search read: asked again", not bad and len([1 for m, a, b in LOG if a and b]) >= 2, (bad, LOG))
    p = Prog(BASE + "/norange/vbr", "fresh")
    bad = []
    for ms in some[:8]:
        v = p.seek(ms)
        if v["ok"] and v["pcm"] and not right(v, pcm, ms, rate) and v["err"] == 0:
            bad.append((ms, v["n"]))
    p.close()
    check("Range ignored: never wrong audio", not bad, bad)
    p = Prog(BASE + "/down/vbr", "fresh")
    v = p.seek(17000)
    p.close()
    check("network gone during the search: network error", not v["ok"] and v["err"] in (10, 11), v)
    p = Prog(BASE + "/stall/vbr", "fresh", "300")
    t = time.time()
    v = p.seek(17000)
    check("cancelled during a stalled read: at once", not v["ok"] and v["err"] == 8 and v["ms"] < 800 and
          time.time() - t < 1.5, v)
    p.close()
    RTT[:] = [0.15, 0.1, 0]
    bad, most, reqs, kb, end = run("f", "vbr", pcm, rate, some[:6], "fresh")
    check("slow server: exact", not bad, bad)
    RTT[:] = [0, 0, 0]


if BENCH:
    bench()
else:
    test()
    sys.exit(1 if fails else 0)
