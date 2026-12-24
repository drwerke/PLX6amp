# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""The connection choice with real requests to fake servers.  Usage: race.py PROGRAM TEMP_DIR"""
import os, socket, socketserver, ssl, subprocess, sys, threading

BIN, TMP = sys.argv[1], sys.argv[2]
os.makedirs(TMP, exist_ok=True)


def sh(*a):
    subprocess.run(a, cwd=TMP, check=True, capture_output=True)


for ca in ("ca", "other"):
    sh("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", ca + ".key", "-out", ca + ".pem",
       "-days", "2", "-subj", "/CN=" + ca, "-addext", "basicConstraints=critical,CA:TRUE")
    open(os.path.join(TMP, ca + ".ext"), "w").write("subjectAltName=IP:127.0.0.1\nbasicConstraints=CA:FALSE\n")
    sh("openssl", "req", "-newkey", "rsa:2048", "-nodes", "-keyout", ca + "-leaf.key", "-out", ca + ".csr", "-subj", "/CN=x")
    sh("openssl", "x509", "-req", "-in", ca + ".csr", "-CA", ca + ".pem", "-CAkey", ca + ".key", "-CAcreateserial",
       "-out", ca + "-leaf.pem", "-days", "2", "-extfile", ca + ".ext")


def server(machine, cert=None):
    """An HTTP or HTTPS server answering /identity; machine None = accepts and stays silent."""
    hits = []
    quiet = threading.Event()

    class H(socketserver.BaseRequestHandler):
        def handle(self):
            s = self.request
            hits.append(1)
            try:
                if machine is None:
                    quiet.wait(20)
                    return
                if cert:
                    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
                    ctx.load_cert_chain(os.path.join(TMP, cert + "-leaf.pem"), os.path.join(TMP, cert + "-leaf.key"))
                    s = ctx.wrap_socket(s, server_side=True)
                if not s.recv(4096).startswith(b"GET /identity "):
                    return
                body = ('{"MediaContainer":{"size":0,"machineIdentifier": "%s","version":"1"}}' % machine).encode()
                s.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % len(body) + body)
            except (OSError, ssl.SSLError):
                pass

    class S(socketserver.ThreadingTCPServer):
        daemon_threads = True

    s = S(("127.0.0.1", 0), H)
    threading.Thread(target=s.serve_forever, daemon=True).start()
    return "%s://127.0.0.1:%d" % ("https" if cert else "http", s.server_address[1]), hits


def closed():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def race(*addresses, machine="abc"):
    p = subprocess.run([BIN, "net", os.path.join(TMP, "ca.pem"), machine] + ["%s,%d,%d,%d" % a for a in addresses],
                       capture_output=True, text=True, timeout=40)
    if p.returncode or p.stderr:
        sys.exit("FAILED: %s%s" % (p.stdout, p.stderr))
    return p.stdout


def check(name, cond, out):
    if not cond:
        sys.exit("FAILED: %s\n%s" % (name, out))
    print("  %s: ok" % name)


LOCAL, REMOTE, RELAY = 0, 1, 2
good, _ = server("abc", "ca")
plain, plain_hits = server("abc")
o = race((good, LOCAL, 0, -1), (plain, LOCAL, 1, 0))
check("https good: cleartext not tried", "result 0" in o and not plain_hits, o)

bad, _ = server("abc", "other")
o = race((bad, LOCAL, 0, -1), (plain, LOCAL, 1, 0))
check("https refused, http good", "chosen 1 route=0 clear=1" in o and "refused=1" in o, o)

o = race(("https://name.invalid:32400", LOCAL, 0, -1), (plain, LOCAL, 1, 0))
check("name not resolved, http good", "result 1" in o, o)

wrong, _ = server("someone-else", "ca")
wrong_plain, _ = server("someone-else")
before = len(plain_hits)
o = race((wrong, LOCAL, 0, -1), (plain, LOCAL, 1, 0), (good, REMOTE, 0, -1))
check("wrong identifier over https", "result 2" in o and "wrong=1" in o and len(plain_hits) == before, o)
o = race((wrong_plain, LOCAL, 0, -1), (good, REMOTE, 0, -1))
check("wrong identifier over http", "result 1" in o and "wrong=1" in o, o)
o = race((wrong_plain, LOCAL, 0, -1), machine="-")
check("address typed by hand: any server", "result 0" in o, o)

port = closed()
before = len(plain_hits)
o = race(("https://127.0.0.1:%d" % port, LOCAL, 0, -1), (plain, LOCAL, 1, 0))
check("nobody listening: no cleartext fallback", "result -1" in o and len(plain_hits) == before, o)

mute, _ = server(None)
mutes = [server(None)[0] for _ in range(14)]
o = race(*[(m, LOCAL, 0, -1) for m in mutes], (good, REMOTE, 0, -1))
ms = int(o.split(" ms=")[1].split()[0])
check("14 silent local + remote over TLS (%d ms)" % ms, "chosen 14 route=1" in o and ms < 2000, o)
o = race((mute.replace("http:", "https:"), LOCAL, 0, -1), (plain, LOCAL, 1, 0))
check("silent handshake, then http", "result 1" in o, o)
