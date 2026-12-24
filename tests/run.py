# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""Host tests: fake server (HTTP and HTTPS) checking the C program.  Usage: run.py PROGRAM TEMP_DIR"""
import array, os, socketserver, ssl, subprocess, sys, threading, time, warnings
warnings.simplefilter("ignore", DeprecationWarning)

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import make_flac

BIN, TMP = sys.argv[1], sys.argv[2]
os.makedirs(TMP, exist_ok=True)
BODY = bytes((i * 7 + i // 251) & 255 for i in range(200000))
FILES, PCM = {}, {}
dropped = set()
CONNS, PATHS, HEADS = [0], [], []
RANGES = []                     # (path, Range) of the /p/ requests


def sh(*a):
    subprocess.run(a, cwd=TMP, check=True, capture_output=True)


def ca(name):
    sh("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", name + ".key", "-out", name + ".pem",
       "-days", "2", "-subj", "/CN=" + name, "-addext", "basicConstraints=critical,CA:TRUE")


def leaf(name, signer, san):
    open(os.path.join(TMP, name + ".ext"), "w").write("subjectAltName=%s\nbasicConstraints=CA:FALSE\n" % san)
    sh("openssl", "req", "-newkey", "rsa:2048", "-nodes", "-keyout", name + ".key", "-out", name + ".csr", "-subj", "/CN=x")
    sh("openssl", "x509", "-req", "-in", name + ".csr", "-CA", signer + ".pem", "-CAkey", signer + ".key",
       "-CAcreateserial", "-out", name + ".pem", "-days", "2", "-extfile", name + ".ext")


class H(socketserver.BaseRequestHandler):
    def handle(self):
        s = self.request
        CONNS[0] += 1
        try:
            if isinstance(s, ssl.SSLSocket):
                s.do_handshake()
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
                PATHS.append(path)
                rng, span = 0, None
                for l in lines:
                    if l.lower().startswith("range: bytes="):
                        a, _, b = l.split("=")[1].partition("-")
                        rng = int(a)
                        span = (rng, int(b)) if b else None
                if not self.reply(s, path, rng, span):
                    break
            if isinstance(s, ssl.SSLSocket):
                s.unwrap()
        except (OSError, ssl.SSLError, ValueError):
            pass

    def reply(self, s, path, rng, span):
        def head(extra, status="200 OK"):
            s.sendall(("HTTP/1.1 %s\r\n%sConnection: close\r\n\r\n" % (status, extra)).encode())

        def chunks(data, end=True):
            p, n = 0, 1
            while p < len(data):
                c = data[p:p + n]
                s.sendall(b"%x;x=1\r\n" % len(c) + c + b"\r\n")
                p += len(c)
                n = n * 3 % 8191 + 1
            if end:
                s.sendall(b"0\r\nX-T: 1\r\n\r\n")

        kind, _, name = path.partition("?")[0].strip("/").partition("/")
        if kind == "p":
            return self.part(s, name, rng, span)
        if kind == "ka":                # persistent connection
            if name == "chunked":
                s.sendall(b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n")
                chunks(BODY)
                return True
            extra = "Connection: close\r\n" if name == "bye" else ""
            s.sendall(("HTTP/1.1 200 OK\r\nContent-Length: %d\r\n%s\r\n" % (len(BODY), extra)).encode() + BODY)
            if name == "die":            # closes without announcing it
                time.sleep(0.1)
                return False
            return name != "bye"
        if kind == "trans":             # fake transcoding: chunked from the requested second, drops the first time
            sec = int(path.split("offset=")[1])
            data = FILES[name]
            if name == "a16":
                chunks_head = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
                s.sendall(chunks_head.encode())
                if "trans" not in dropped:
                    dropped.add("trans")
                    chunks(data[:len(data) * 3 // 4], end=False)
                else:
                    chunks(FILES["b16"])
            return False
        if kind == "fmt":               # AAC on trial: fmt/CASE/{original,aac,mp3}
            case, what = name.split("/")
            if what == "original":
                head("Content-Length: 500\r\n")
                s.sendall(BODY[:500])
            elif what == "mp3" and case != "gone":
                data = FILES["b16"]
                head("Content-Length: %d\r\n" % len(data))
                s.sendall(data)
            elif case == "ok" or (case == "busy1" and path in PATHS[:-1]):
                head("Transfer-Encoding: chunked\r\n")
                chunks(FILES["a16"])
            elif case in ("s400", "s404", "s500", "s503", "busy1", "gone"):
                head("Content-Length: 0\r\n", "%s No" % ("503" if case == "busy1" else "404" if case == "gone" else case[1:]))
            elif case == "stall":
                time.sleep(30)
            else:                       # 200 and: nothing, rubbish, or a header without audio
                data = {"empty": b"", "junk": BODY[:3000], "mute": FILES["a16"][:42]}[case]
                head("Transfer-Encoding: chunked\r\n")
                chunks(data)
            return False
        if kind == "nope":
            head("Content-Length: 0\r\n", "400 Bad Request")
        elif kind == "len":
            head("Content-Length: %d\r\n" % len(BODY))
            s.sendall(BODY)
        elif kind == "chunked":
            head("Transfer-Encoding: chunked\r\n")
            chunks(BODY)
        elif kind == "close":
            head("")
            s.sendall(BODY)
        elif kind == "trunc":
            head("Content-Length: %d\r\n" % len(BODY))
            s.sendall(BODY[:1000])
        elif kind == "trunc-chunk":
            head("Transfer-Encoding: chunked\r\n")
            chunks(BODY[:5000], end=False)
        elif kind == "badchunk":
            head("Transfer-Encoding: chunked\r\n")
            s.sendall(b"zz\r\nabc\r\n0\r\n\r\n")
        elif kind == "404":
            head("Content-Length: 0\r\n", "404 Not Found")
        elif kind == "stall":
            head("Content-Length: 10000\r\n")
            s.sendall(b"x" * 100)
            time.sleep(4)
        elif kind == "junk":            # first answer cannot be decoded, then the FLAC
            d = FILES["a16"] if name == "a16" else BODY
            head("Content-Length: %d\r\n" % len(d))
            s.sendall(d)
        elif kind == "flac" and name not in FILES:
            head("Content-Length: 0\r\n", "404 Not Found")
        elif kind == "flac":
            d = FILES[name]
            head("Content-Length: %d\r\n" % (len(d) - rng), "206 Partial Content" if rng else "200 OK")
            s.sendall(d[rng:])
        elif kind == "head":            # header requests: the Range with an end is honoured
            d = FILES[name]
            HEADS.append((name, span))
            part = d[span[0]:span[1] + 1]
            head("Content-Length: %d\r\n" % len(part), "206 Partial Content")
            s.sendall(part)
        elif kind == "flacchunk":
            head("Transfer-Encoding: chunked\r\n")
            chunks(FILES[name])
        elif kind == "drop":            # the first time the connection drops halfway
            d = FILES[name]
            head("Content-Length: %d\r\n" % (len(d) - rng), "206 Partial Content" if rng else "200 OK")
            if not rng and path not in dropped:
                dropped.add(path)
                s.sendall(d[:len(d) // 2])
            else:
                s.sendall(d[rng:])
        elif kind == "slow":            # pause after a third: longer than that third lasts, also on a slow (TSan) build
            d = FILES[name]
            head("Content-Length: %d\r\n" % len(d))
            s.sendall(d[:len(d) // 3])
            time.sleep(3.5)
            s.sendall(d[len(d) // 3:])


def part(self, s, what, rng, span):
    """Files with Range and ETag, and the ways a server can get them wrong. span = the request for the head."""
    mode, _, name = what.partition("/")
    RANGES.append((what, span or (rng, None)))

    def send(status, data, extra=""):
        s.sendall(("HTTP/1.1 %s\r\nContent-Length: %d\r\n%sConnection: close\r\n\r\n"
                   % (status, len(data), extra)).encode() + data)

    if name not in FILES:
        send("404 Not Found", b"")
        return False
    d = FILES[name]
    a, b = span if span else (rng, len(d) - 1)
    b = min(b, len(d) - 1)
    tag = "ETag: \"%s\"\r\n" % ("v2" if mode == "changed" and not span else "v1")
    extra = "Content-Range: bytes %d-%d/%d\r\n" % (a, b, len(d)) + tag
    body = d[a:b + 1]
    if mode == "norange" or (mode == "norange-later" and rng):
        send("200 OK", d, tag)
    elif mode == "stall":
        time.sleep(3)
    elif mode == "cut" or (mode == "cut-later" and rng and what not in dropped):
        dropped.add(what)
        s.sendall(("HTTP/1.1 206 Partial Content\r\nContent-Length: %d\r\n%sConnection: close\r\n\r\n"
                   % (len(body), extra)).encode() + body[:len(body) // 2])
    elif mode == "trickle":
        s.sendall(("HTTP/1.1 206 Partial Content\r\nContent-Length: %d\r\n%s\r\n" % (len(body), extra)).encode())
        for i in range(0, len(body), 4096):
            s.sendall(body[i:i + 4096])
            time.sleep(0.05)
    else:
        if mode == "slow-open" or (mode == "slow-later" and not span):
            time.sleep(1.2)
        send("206 Partial Content" if span or rng else "200 OK", body, extra if span or rng else tag)
    return False


H.part = part


class Srv(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True
    ctx = None

    def get_request(self):
        s, a = super().get_request()
        if self.ctx:
            s = self.ctx.wrap_socket(s, server_side=True, do_handshake_on_connect=False)
        return s, a

    def handle_error(self, request, client_address):
        pass


def server(cert=None, maxver=None):
    s = Srv(("127.0.0.1", 0), H)
    if cert:
        s.ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        s.ctx.load_cert_chain(os.path.join(TMP, cert + ".pem"), os.path.join(TMP, cert + ".key"))
        if maxver:
            s.ctx.minimum_version = ssl.TLSVersion.TLSv1
            s.ctx.maximum_version = maxver
    threading.Thread(target=s.serve_forever, daemon=True).start()
    return s.server_address[1]


def run(*args):
    r = subprocess.run([BIN] + list(args), capture_output=True, text=True, timeout=90)
    if r.returncode or "ERROR: " in r.stderr or "runtime error" in r.stderr:
        raise SystemExit("program failed %s: %s\n%s" % (args, r.stdout, r.stderr[-4000:]))
    return r.stdout


def kv(out):
    return dict(t.split("=", 1) for t in out.split() if "=" in t)


fails = 0


def check(name, cond, info=""):
    global fails
    print(("ok    " if cond else "FAIL  ") + name + ("" if cond else "  " + str(info)))
    fails += not cond


ca("ca")
ca("other")
leaf("good", "ca", "DNS:localhost,IP:127.0.0.1")
leaf("wrong", "ca", "DNS:other.example")
leaf("untrusted", "other", "DNS:localhost,IP:127.0.0.1")
cafile = os.path.join(TMP, "ca.pem")
for name, args in {"a16": (44100, 16, 2, 2.0, 1), "b16": (44100, 16, 2, 1.0, 2), "h24": (96000, 24, 2, 1.5, 3),
                   "m16": (48000, 16, 1, 1.0, 4), "long": (44100, 16, 2, 6.0, 5)}.items():
    p = os.path.join(TMP, name + ".flac")
    PCM[name] = make_flac.make(p, *args)
    FILES[name] = open(p, "rb").read()

check("ring buffer, queue, plurals and private addresses", "unit ok" in run("unit"))
check("library shuffle: coverage, refills, errors, restore (50,000 tracks)", "shuffle ok" in run("unit"))
plain, tls = server(), server("good")
wrong, untrusted = server("wrong"), server("untrusted")
old = server("good", ssl.TLSVersion.TLSv1_1)
out = os.path.join(TMP, "body.bin")
for scheme, port, host in (("http", plain, "127.0.0.1"), ("https", tls, "localhost"), ("https", tls, "127.0.0.1")):
    base = "%s://%s:%d/" % (scheme, host, port)
    for path in ("len", "chunked", "close"):
        r = kv(run("get", base + path, cafile, out))
        check("%s %s %s" % (scheme, host, path), r["err"] == "0" and r["status"] == "200" and r["read"] == "0"
              and open(out, "rb").read() == BODY, r)
    for path, want in (("trunc", "10"), ("trunc-chunk", "10"), ("badchunk", "9")):
        r = kv(run("get", base + path, cafile))
        check("%s %s %s reported" % (scheme, host, path), r["read"] == want, r)
r = kv(run("get", "http://127.0.0.1:%d/404" % plain, cafile))
check("404", r["status"] == "404" and r["err"] == "0", r)
r = kv(run("get", "http://127.0.0.1:%d/stall" % plain, cafile))
check("read timeout", r["read"] == "7", r)
r = kv(run("get", "https://localhost:%d/len" % tls, cafile))
check("TLS 1.2 or later reported", r["ver"] in ("TLSv1.2", "TLSv1.3"), r)
r = run("get", "https://localhost:%d/len" % wrong, cafile)
check("wrong host name rejected", "err=6 " in r and "mismatch" in r.lower(), r)
r = run("get", "https://127.0.0.1:%d/len" % wrong, cafile)
check("wrong IP rejected", "err=6 " in r, r)
r = run("get", "https://localhost:%d/len" % untrusted, cafile)
check("unknown CA rejected", "err=6 " in r, r)
r = kv(run("get", "https://localhost:%d/len" % old, cafile))
check("TLS 1.1 rejected", r["err"] == "5", r)
r = kv(run("get", "https://localhost:%d/len" % tls, os.path.join(TMP, "missing.pem")))
check("no connection without a CA list", r["err"] == "5", r)
for url in ("http://8.8.8.8/x", "http://[2001:db8::1]/x", "http://100.64.0.1/"):
    r = kv(run("get", url, cafile))
    check("cleartext refused " + url, r["err"] == "3", r)
for url in ("ftp://x/", "http://a b/", "http://user@127.0.0.1/"):
    r = kv(run("get", url, cafile))
    check("URL rejected " + url, r["err"] == "1", r)

base = "https://localhost:%d/" % tls
for kind in ("flac", "flacchunk", "drop"):
    for name in ("a16", "h24", "m16"):
        if kind == "drop" and name != "a16":
            continue
        o = kv(run("flac", base + kind + "/" + name, cafile, out))
        check("decoding %s %s = expected PCM" % (kind, name),
              o["opened"] == "1" and o["last"] == "0" and open(out, "rb").read() == PCM[name]
              and (kind != "drop" or o["resumes"] == "1"), o)


def nozero(b):
    return b"".join(b[i:i + 4] for i in range(0, len(b), 4) if b[i:i + 4] != b"\0\0\0\0")


res = run("play", "fast", cafile, out, base + "flac/a16", base + "drop/b16")
got = open(out, "rb").read()
check("two-track queue, gapless, with resume", nozero(got) == PCM["a16"] + PCM["b16"] and "errors=0" in res
      and "resumes=1" in res and "track=0" in res and "track=1" in res, res)
res = run("play", "fast", cafile, out, base + "flac/h24", base + "404", base + "flac/m16")
n = len(nozero(open(out, "rb").read())) // 4
want = 1.5 * 44100 + 1.0 * 44100
check("resampling 96k and 48k to 44.1k, 404 track skipped", abs(n - want) < 200 and "errors=1" in res
      and "status=404" in res, (n, want, res))
res = run("play", "real", cafile, out, base + "slow/long")
o = kv(res.split("underruns")[-1].join(["underruns", ""]))
check("slow network: underrun counted, then no data lost", nozero(open(out, "rb").read()) == PCM["long"]
      and int(o["underruns"]) >= 1 and o["errors"] == "0", res)
res = None
def lines(o):
    return [dict(t.split("=") for t in l.split(",")) for l in o.split()]


for scheme, port in (("http", plain), ("https", tls)):
    b = "%s://127.0.0.1:%d/ka/" % (scheme, port)
    n0 = CONNS[0]
    r = lines(run("ka", cafile, b + "len", b + "chunked", b + "len"))
    check(scheme + " keep-alive: three requests, one connection", CONNS[0] - n0 == 1
          and [x["reused"] for x in r] == ["0", "1", "1"] and all(x["bytes"] == str(len(BODY)) for x in r), (CONNS[0] - n0, r))
    n0 = CONNS[0]
    r = lines(run("ka", cafile, b + "bye", b + "len", "flush", b + "len"))
    check(scheme + " Connection: close and flush honoured", CONNS[0] - n0 == 3 and all(x["reused"] == "0" for x in r), r)
    if scheme == "https":
        check("TLS session resumed on the new connection", r[0]["resumed"] == "0" and r[1]["resumed"] == "1"
              and r[2]["resumed"] == "1", r)
    n0 = CONNS[0]
    r = lines(run("ka", cafile, b + "die", "sleep", b + "len"))
    check(scheme + " dead pooled connection: new one, no error", CONNS[0] - n0 == 2 and r[1]["err"] == "0"
          and r[1]["bytes"] == str(len(BODY)), r)
r = lines(run("ka", cafile, "https://localhost:%d/ka/len" % tls, "https://127.0.0.1:%d/ka/len" % tls))
check("no reuse or resumption across different names", r[1]["reused"] == "0" and r[1]["resumed"] == "0", r)


def frames(name, ms, rate, n=4096):
    at = ms * rate // 1000
    return PCM[name][at * 4:(at + n) * 4]


for name, rate, secs in (("long", 44100, 6000), ("h24", 96000, 1500), ("m16", 48000, 1000)):
    marks = [secs // 2, secs // 10, secs * 8 // 10, 0, secs // 3]
    del PATHS[:]
    o = run("seek", base + "flac/" + name, cafile, out, *[str(m) for m in marks])
    check("FLAC %s seek forwards and backwards = PCM" % name, "opened=1" in o and "err=0" in o and "=0 " not in o
          and open(out, "rb").read() == b"".join(frames(name, m, rate) for m in marks), (o, len(PATHS)))

res = run("play", "at=3000", cafile, out, base + "flac/long")
got = nozero(open(out, "rb").read())
check("FLAC started at 3 s", got == PCM["long"][3 * 44100 * 4:] and "errors=0" in res, (len(got), res))

del PATHS[:]
res = run("play", "fast", cafile, out, "off:" + base + "trans/a16")
got = nozero(open(out, "rb").read())
offs = [p for p in PATHS if "offset=" in p]
check("dropped transcode: requested again with the offset reached", len(offs) >= 2 and offs[0].endswith("offset=0")
      and offs[1].endswith("offset=1") and "resumes=1" in res and "errors=0" in res, (offs, res))
del PATHS[:]
res = run("play", "at=2500", cafile, out, "off:" + base + "trans/a16")
got = nozero(open(out, "rb").read())
check("offset in whole seconds, the rest discarded", [p for p in PATHS][0].endswith("offset=2"), (PATHS, res))

res = run("play", "fast", cafile, out, "fb:" + base + "flac")
check("direct opening failed: falls back to the second format", nozero(open(out, "rb").read()) == PCM["a16"]
      and "r0:0:0,r0:0:1," in res and "errors=0" in res, res)

res = run("play", "fast", cafile, out, "fb:" + base + "junk")
check("undecodable content: fallback", nozero(open(out, "rb").read()) == PCM["a16"] and "errors=0" in res, res)

# ---- AAC on trial (the choice itself, the decision answers and the sniffing: t_fmt.c)
check("format choice: decision answers, refusals remembered, network and busy servers not", "fmt ok" in run("fmt"))


def trial(*items, mode="fast"):
    del PATHS[:]
    o = run("play", mode, cafile, out, *[k + ":" + base + "fmt/" + c for k, c in (i.split(":") for i in items)])
    asked = [p.split("/", 2)[2].split("?")[0] for p in PATHS if p.startswith("/fmt/")]
    return nozero(open(out, "rb").read()), o.split("refused=")[0], o.split("refused=")[1].split()[0], asked


check("format heard: AAC when it plays, MP3 after the fallback", "mode=2" in run("play", "fast", cafile, out,
      "aac:" + base + "fmt/ok") and "mode=1" in run("play", "fast", cafile, out, "aac:" + base + "fmt/junk")
      and "mode=1" in run("play", "fast", cafile, out, "aac:" + base + "fmt/mute"))
got, res, refused, asked = trial("aac:ok", "aac:ok")
check("AAC accepted: heard, asked for both tracks", got == PCM["a16"] * 2 and "errors=0" in res and refused == "0"
      and asked[:2] == ["ok/aac"] * 2, (res, asked))
for case in ("s400", "s404"):
    got, res, refused, asked = trial("aac:" + case, "aac:" + case)
    check("AAC refused with %s at the start: MP3, remembered" % case[1:], got == PCM["b16"] * 2 and "errors=0" in res
          and refused == "1" and asked[:3] == [case + "/aac", case + "/mp3", case + "/mp3"], (res, refused, asked))
for case, what in (("empty", "empty stream"), ("junk", "corrupt stream"), ("mute", "stream without audio"), ("s500", "500")):
    got, res, refused, asked = trial("aac:" + case)
    check("AAC %s: MP3, one strike only" % what, got == PCM["b16"] and "errors=0" in res and refused == "0"
          and asked[:2] == [case + "/aac", case + "/mp3"], (res, refused, asked))
    got, res, refused, asked = trial("aac:" + case, "aac:" + case, "aac:" + case)
    check("AAC %s twice: remembered" % what, got == PCM["b16"] * 3 and refused == "1"
          and asked[:5] == [case + "/aac", case + "/mp3"] * 2 + [case + "/mp3"], (res, refused, asked))
got, res, refused, asked = trial("aac:busy1")
check("503 once: AAC asked again, nothing remembered", got == PCM["a16"] and refused == "0"
      and asked[:2] == ["busy1/aac"] * 2, (res, refused, asked))
got, res, refused, asked = trial("aac:s503")
check("503 all along: no MP3 request, nothing remembered", not got and "errors=1" in res and refused == "0"
      and set(asked) == {"s503/aac"}, (res, refused, asked))
got, res, refused, asked = trial("aac:stall")
check("timeout: network, not a refusal", not got and "net=1" in res and refused == "0"
      and set(asked) == {"stall/aac"}, (res, refused, asked))
got, res, refused, asked = trial("aac:gone")
check("MP3 refused too: the track is at fault, nothing remembered", not got and "errors=1" in res and refused == "0",
      (res, refused, asked))
got, res, refused, asked = trial("orig:ok")
check("original that does not open -> AAC", got == PCM["a16"] and "errors=0" in res
      and asked[:2] == ["ok/original", "ok/aac"], (res, asked))
for case in ("junk", "s404"):
    got, res, refused, asked = trial("orig:" + case)
    check("original that does not open -> AAC %s -> MP3" % case, got == PCM["b16"] and "errors=0" in res
          and asked[:3] == [case + "/original", case + "/aac", case + "/mp3"], (res, asked))
del PATHS[:]
got, res, refused, asked = trial("aac:ok", mode="at=2500")
check("AAC seek: offset in seconds, the rest discarded", PATHS[0].endswith("ok/aac?offset=2")
      and got == PCM["a16"][44100 // 2 * 4:], (PATHS[:2], len(got)))
got, res, refused, asked = trial("aac:s404", mode="at=2500")
check("AAC seek refused: MP3 at the same offset", PATHS[1].endswith("s404/mp3?offset=2") and "errors=0" in res, PATHS[:3])

res = run("play", "fast", cafile, out, base + "flac/b16", "https://127.0.0.1:1/x", base + "flac/a16")
check("network lost: stays on the item instead of skipping through the queue", nozero(open(out, "rb").read()) == PCM["b16"]
      and "net=1" in res and "item=1 final_ms=0" in res and "track=2" not in res, res)

res = run("play", "resched", cafile, out, base + "flac/long", base + "flac/a16", base + "flac/m16")
got = nozero(open(out, "rb").read())
m = 44100 * 4
check("queue changed: the prepared track is replaced", got.startswith(PCM["long"]) and "track=2" in res
      and "track=1" not in res and abs(len(got) - len(PCM["long"]) - m) < 800 and "errors=0" in res, (len(got), res))

res = run("play", "resched", cafile, out, base + "flac/long", base + "flac/a16")
check("queue changed: prepared track removed, only the first remains", nozero(open(out, "rb").read()) == PCM["long"]
      and "track=1" not in res and "errors=0" in res, res)
res = run("play", "append", cafile, out, base + "flac/long", base + "flac/a16")
check("track added after decoding ended: plays next", nozero(open(out, "rb").read()) == PCM["long"] + PCM["a16"]
      and "track=1" in res and "errors=0" in res, res)

res = run("play", "cancel", cafile, out, "http://127.0.0.1:%d/stall" % plain)
check("quick cancel during a stall", int(kv(res)["stop_ms"]) < 500, res)

# ---- volume levelling and sleep timer
def tagged(data, comments, padding=0):
    """The FLAC with its comment block replaced, and optionally a large picture-sized block before it."""
    at, blocks = 4, []
    while True:
        last, kind, n = data[at] >> 7, data[at] & 127, int.from_bytes(data[at + 1:at + 4], "big")
        blocks.append((kind, data[at + 4:at + 4 + n]))
        at += 4 + n
        if last:
            break
    vc = (1).to_bytes(4, "little") + b"t" + len(comments).to_bytes(4, "little")
    for c in comments:
        vc += len(c).to_bytes(4, "little") + c.encode()
    blocks = [b for b in blocks if b[0] not in (1, 4)]
    if padding:
        blocks.append((1, bytes(padding)))
    blocks.append((4, vc))
    out = b"fLaC"
    for i, (kind, body) in enumerate(blocks):
        out += bytes([kind | (0x80 if i == len(blocks) - 1 else 0)]) + len(body).to_bytes(3, "big") + body
    return out + data[at:]


def scale(pcm, q):
    a = array.array("h", pcm)
    return array.array("h", [max(-32768, min(32767, (x * q + 2048) >> 12)) for x in a]).tobytes()


def q12(db):
    return round(4096 * 10 ** (db / 20))


OFF, TRACK, ALBUM, AUTO = 0, 1, 2, 3
FILES["ta"] = tagged(FILES["a16"], ["REPLAYGAIN_TRACK_GAIN=-6.00 dB", "REPLAYGAIN_ALBUM_GAIN=-3.00 dB",
                                    "REPLAYGAIN_TRACK_PEAK=0.51", "REPLAYGAIN_ALBUM_PEAK=0.51"])
FILES["tb"] = tagged(FILES["b16"], ["replaygain_track_gain=-9 dB", "replaygain_album_gain=-3 dB"])
FILES["loud"] = tagged(FILES["a16"], ["REPLAYGAIN_TRACK_GAIN=+12 dB", "REPLAYGAIN_TRACK_PEAK=0.51"])
FILES["broken"] = tagged(FILES["a16"], ["REPLAYGAIN_TRACK_GAIN=loud", "REPLAYGAIN_TRACK_PEAK="])
FILES["art"] = tagged(FILES["b16"], ["REPLAYGAIN_TRACK_GAIN=-9 dB"], padding=150000)
PCM["long2"] = PCM["long"]


def gplay(mode, urls, preamp=0, untagged=0, albums="0000", action="none"):
    o = run("gain", "play", cafile, out, str(mode), str(preamp), str(untagged), albums, action, *urls)
    return open(out, "rb").read(), o


check("levelling: tags, choice, exact gain, ramps, limiter, fade", "gain ok" in run("gain", "unit"))
f = base + "flac/"
got, o = gplay(OFF, [f + "ta", f + "tb"], preamp=6000, untagged=-6000)
check("levelling off: PCM identical", nozero(got) == PCM["a16"] + PCM["b16"] and "errors=0" in o, o)
got, o = gplay(TRACK, [f + "a16", f + "broken", f + "b16"])
check("untagged and malformed tags with neutral gain 0 dB: PCM identical",
      nozero(got) == PCM["a16"] * 2 + PCM["b16"] and "errors=0" in o, o)
got, o = gplay(TRACK, [f + "ta", f + "tb", f + "a16"], untagged=-6000)
check("per track: exact gain, changing at the exact sample between gapless FLACs",
      nozero(got) == scale(PCM["a16"], q12(-6)) + scale(PCM["b16"], q12(-9)) + scale(PCM["a16"], q12(-6))
      and "errors=0" in o, o)
got, o = gplay(ALBUM, [f + "ta", f + "tb"])
check("per album: one gain for both", nozero(got) == scale(PCM["a16"] + PCM["b16"], q12(-3)), o)
got, o = gplay(AUTO, [f + "ta", f + "tb", f + "ta"], albums="110")
check("automatic: album gain inside an album, track gain otherwise",
      nozero(got) == scale(PCM["a16"] + PCM["b16"], q12(-3)) + scale(PCM["a16"], q12(-6)), o)
got, o = gplay(TRACK, [f + "loud"])
peak = max(abs(x) for x in array.array("h", got))
check("boost capped by the peak: no clipping", nozero(got) == scale(PCM["a16"], int(4096 / 0.51)) and peak < 32767, peak)
got, o = gplay(TRACK, [f + "a16"], preamp=12000)
peak = max(abs(x) for x in array.array("h", got))
check("boost without a peak: soft limiter, full scale never reached", 29000 < peak < 32767 and "errors=0" in o, peak)
got, o = gplay(TRACK, ["rg=-6|" + f + "a16", "rg=-12|" + f + "tb"])
check("server value used only when the file has none",
      nozero(got) == scale(PCM["a16"], q12(-6)) + scale(PCM["b16"], q12(-9)), o)
del HEADS[:]
got, o = gplay(TRACK, ["orig=" + base + "head/ta|" + f + "a16", "orig=" + base + "head/art|" + f + "b16"])
n = len(PCM["a16"])
body = nozero(got)
check("converted stream: tags from the start of the original, with Range",
      body[n:] == scale(PCM["b16"], q12(-9)) and body[n - 40000:n] == scale(PCM["a16"][-40000:], q12(-6))
      and HEADS[0] == ("ta", (0, 65535)) and [h[0] for h in HEADS] == ["ta", "art", "art"]
      and all(b - a == 65535 for _, (a, b) in HEADS), (len(body), n, HEADS, o))
got, o = gplay(TRACK, ["orig=" + base + "404|" + f + "a16"])
check("original not readable: neutral gain, no track error", nozero(got) == PCM["a16"] and "errors=0" in o, o)
got, o = gplay(TRACK, [f + "ta"], action="change")
cut = 20 * 1024 * 4
check("setting changed while playing: ramp, then the original samples",
      got[:cut] == scale(PCM["a16"], q12(-6))[:cut] and got[cut + 30000 * 4:len(PCM["a16"])] ==
      PCM["a16"][cut + 30000 * 4:] and got[cut:cut + 4000] != PCM["a16"][cut:cut + 4000], o)
got, o = gplay(OFF, [f + "long"], action="fade")
a = array.array("h", got)
check("sleep fade: silence after the asked time", got[:cut] == PCM["long"][:cut]
      and not any(a[2 * (20 * 1024 + 22100):]) and any(a[2 * 30000:2 * 31000]), o)
got, o = gplay(TRACK, [f + "ta", f + "tb"], action="sleep")
check("stop at the end of the track: nothing of the next one before the pause",
      "slept item=1 pos=0" in o and nozero(got) == scale(PCM["a16"], q12(-6)) + scale(PCM["b16"], q12(-9)), o)

# ---- equaliser and crossfade (t_fx.c)
o = run("fx")
check("equaliser and crossfade: response, identity, saturation, changes, fades sample by sample", "fx ok" in o, o[-2000:])

# ---- the head of the next track (t_prep.c)
o = run("prep", "unit", cafile, base[:-1])
check("head: one at a time, one try, limit, cancel, memory, quick \"next\", late callbacks", "prep ok" in o, o[-2000:])


def head_play(mode, name, fetch="fetch", pace="fast", limit=131072):
    del RANGES[:]
    o = kv(run("prep", "play", cafile, out, str(limit), fetch, pace, base + "p/" + mode + "/" + name))
    return open(out, "rb").read(), o, list(RANGES)


plain_pcm, o, r = head_play("part", "long", "plain")
check("without a head: one plain request", nozero(plain_pcm) == PCM["long"] and o["prepared"] == "0"
      and r == [("part/long", (0, None))] and o["errors"] == "0", (o, r))
got, o, r = head_play("part", "long")
check("with a head: the same audio sample for sample, one request for the rest",
      nozero(got) == PCM["long"] and o["prepared"] == "1" and o["held"] == "131072" and o["after"] == "0"
      and o["errors"] == "0" and o["resumes"] == "0" and r == [("part/long", (0, 131071)), ("part/long", (131072, None))],
      (o, r))
FILES["art40k"] = tagged(FILES["long"], ["REPLAYGAIN_TRACK_GAIN=0 dB"], padding=40000)
got, o, r = head_play("part", "art40k")
check("a cover within the head is skipped in memory", nozero(got) == PCM["long"] and o["prepared"] == "1"
      and len(r) == 2, (o, r))
got, o, r = head_play("slow-open", "long", "plain")
check("slow server: the answer time and the time to the first sound are measured", nozero(got) == PCM["long"]
      and int(o["wait_ms"]) >= 1100 and int(o["first_ms"]) >= 1100, o)
got, o, r = head_play("slow-later", "long", pace="real", limit=262144)
check("slow after the head: it sounds at once, then as an empty buffer, nothing lost or repeated",
      nozero(got) == PCM["long"] and o["prepared"] == "1" and int(o["first_ms"]) < 900 and int(o["wait_ms"]) >= 1100
      and o["errors"] == "0", o)
got, o, r = head_play("cut-later", "long")
check("the rest cut halfway: resumed", nozero(got) == PCM["long"] and o["resumes"] == "1" and o["errors"] == "0",
      (o, r))
got, o, r = head_play("norange", "long")
check("no Range support: no head, ordinary opening", nozero(got) == PCM["long"] and o["held"] == "0"
      and o["prepared"] == "0" and o["errors"] == "0", (o, r))
got, o, r = head_play("norange-later", "long")
check("Range ignored after the head: the whole file is read and what is had is passed over",
      nozero(got) == PCM["long"] and o["errors"] == "0" and o["prepared"] == "1" and len(r) == 2, (o, r))
got, o, r = head_play("changed", "long")
body, n = nozero(got), len(PCM["long"])
# reopened at the millisecond reached: at most 1 ms heard twice
same = 0 <= len(body) - n <= 45 * 4 and body[:100000] == PCM["long"][:100000] and body[-200000:] == PCM["long"][-200000:]
check("file changed after the head: opened again without it, from the point reached", same and o["errors"] == "0",
      (len(body) - n, o, r))

o = run("prep", "modes", cafile, base + "flac/a16", base + "flac/b16", base + "flac/m16")
check("how it was opened follows what is heard, not the track opened ahead", "opened=3 seq=0:1,1:2,2:3," in o, o)
dropped.discard("trans")
o = run("prep", "modes", cafile, base + "trans/a16", base + "flac/b16")
check("resumed another way inside a track: the change is told where it is heard", "opened=3 seq=0:1,0:2,1:3," in o, o)

print("FAILED: %d" % fails)
sys.exit(1 if fails else 0)
