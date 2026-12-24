# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""Heap at steady state: keep-alive HTTPS server with short FLAC tracks + t_mem.  Usage: mem.py PROGRAM TEMP_DIR"""
import os, socketserver, ssl, subprocess, sys, threading

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import make_flac

BIN, TMP = sys.argv[1], sys.argv[2]
os.makedirs(TMP, exist_ok=True)
FILES = []
for i, (rate, bits) in enumerate(((44100, 16), (96000, 24), (48000, 16))):     # two need resampling
    path = os.path.join(TMP, "%d.flac" % i)
    make_flac.make(path, rate, bits, 2, 1.0, i + 1)
    FILES.append(open(path, "rb").read())
cert, key = os.path.join(TMP, "s.pem"), os.path.join(TMP, "s.key")
subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "2",
                "-subj", "/CN=test", "-addext", "subjectAltName=IP:127.0.0.1"], check=True, capture_output=True)


class H(socketserver.BaseRequestHandler):
    def handle(self):
        try:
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
                body = FILES[int(path[6:])] if path.startswith("/flac/") else b"{}" * 200
                end = len(body) - 1 if end is None else min(end, len(body) - 1)
                extra = "Content-Range: bytes %d-%d/%d\r\n" % (start, end, len(body)) if ranged else ""
                s.sendall(("HTTP/1.1 %s\r\nContent-Length: %d\r\n%s\r\n" %
                           ("206 Partial Content" if ranged else "200 OK", end + 1 - start, extra)).encode()
                          + body[start:end + 1])
        except (OSError, ValueError):
            pass


class Srv(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True

    def handle_error(self, request, client_address):
        pass


srv = Srv(("127.0.0.1", 0), H)
srv.tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
srv.tls.load_cert_chain(cert, key)
threading.Thread(target=srv.serve_forever, daemon=True).start()
r = subprocess.run([BIN, "https://127.0.0.1:%d" % srv.server_address[1], cert], capture_output=True, text=True, timeout=600)
print(r.stdout, end="")
if r.returncode or "ERROR: " in r.stderr or "runtime error" in r.stderr:
    print(r.stderr[-6000:])
    sys.exit(1)
