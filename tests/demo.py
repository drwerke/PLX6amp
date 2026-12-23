#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
"""The requests the app makes for the index, playlists, genres and decades, sent to the demonstration server.
It checks the server and the protocol as the app reads them, not the Objective-C code."""
import json, os, sys, threading
from urllib.error import HTTPError
from urllib.parse import quote
from urllib.request import Request, urlopen

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools"))
import demo_server as demo

server = demo.Server(("127.0.0.1", 0), quiet=True)
threading.Thread(target=server.serve_forever, daemon=True).start()
BASE = "http://127.0.0.1:%d" % server.server_address[1]
S = "/library/sections/%s" % demo.SECTION


def ask(method, path, start=None, size=None):
    headers = {} if start is None else {"X-Plex-Container-Start": str(start), "X-Plex-Container-Size": str(size)}
    try:
        with urlopen(Request(BASE + path, method=method, headers=headers), timeout=10) as r:
            body = r.read()
            return r.status, json.loads(body)["MediaContainer"] if body else {}
    except HTTPError as e:
        return e.code, {}


def get(path, start=None, size=None):
    status, mc = ask("GET", path, start, size)
    assert status == 200, (path, status)
    return mc


def keys(mc):
    return [m["ratingKey"] for m in mc.get("Metadata", [])]


# index: the sizes add up to the list, and each letter is found at its position without reading what precedes it
for kind in ("8", "9", "10"):
    path = "%s/all?type=%s&sort=titleSort" % (S, kind)
    total = get(path, 0, 1)["totalSize"]
    at = 0
    for e in get("%s/firstCharacters?type=%s" % (S, kind))["Directory"]:
        first = get(path, at, 1)["Metadata"][0]
        c = demo.plain(first["title"])[0]
        assert e["title"] == (c.upper() if c.isalpha() else "#"), (kind, e, first["title"])
        at += int(e["size"])
    assert at == total
    assert get("%s/firstCharacter?type=%s" % (S, kind))["Directory"]
print("ok    index: positions of every letter in artists, albums and songs")

# genres and decades: albums, their tracks, and one track at a random position as the shuffle asks for it
for field in ("genre", "decade"):
    values = get("%s/%s?type=9" % (S, field))["Directory"]
    albums, tracks = 0, set()
    for v in values:
        a = get("%s/all?type=9&%s=%s&sort=titleSort" % (S, field, v["key"]), 0, 100)
        path = "%s/all?type=10&album.%s=%s&sort=addedAt" % (S, field, v["key"])
        t = get(path, 0, 1000)
        assert a["totalSize"] and t["totalSize"] == sum(x["leafCount"] for x in a["Metadata"])
        assert keys(get(path, t["totalSize"] - 1, 1)) == keys(t)[-1:]
        albums += a["totalSize"]
        tracks.update(keys(t))
    assert albums == get("%s/all?type=9" % S, 0, 1)["totalSize"] and len(tracks) == get("%s/all?type=10" % S, 0, 1)["totalSize"]
print("ok    genres and decades: every album and track in exactly one, pages at any position")

# playlists
assert get("/identity")["machineIdentifier"] == demo.MACHINE
songs = keys(get("%s/all?type=10&sort=titleSort" % S, 0, 6))
uri = lambda k: quote("server://%s/com.plexapp.plugins.library/library/metadata/%s" % (demo.MACHINE, ",".join(k)), safe="")
status, mc = ask("POST", "/playlists?type=audio&smart=0&title=%s&uri=%s" % (quote("Mix & more", safe=""), uri(songs[:3])))
assert status == 200
pl = keys(mc)[0]
items = "/playlists/%s/items" % pl
entries = lambda: [(m["playlistItemID"], m["ratingKey"]) for m in get(items, 0, 500).get("Metadata", [])]
assert [k for _, k in entries()] == songs[:3]
assert ask("PUT", "%s?uri=%s" % (items, uri(songs[3:5])))[0] == 200
e = entries()
assert [k for _, k in e] == songs[:5]
assert ask("PUT", "%s/%s/move" % (items, e[4][0]))[0] == 200                       # to the top
assert [k for _, k in entries()] == [songs[4]] + songs[:4]
assert ask("PUT", "%s/%s/move?after=%s" % (items, e[4][0], e[1][0]))[0] == 200
assert [k for _, k in entries()] == songs[:2] + [songs[4]] + songs[2:4]
assert ask("DELETE", "%s/%s" % (items, e[0][0]))[0] == 200
assert [k for _, k in entries()] == [songs[1], songs[4], songs[2], songs[3]]
assert ask("DELETE", "%s/%s" % (items, e[0][0]))[0] == 404                         # already removed elsewhere
assert ask("PUT", "/playlists/%s?title=%s" % (pl, quote("Renamed?", safe="")))[0] == 200
assert [m["title"] for m in get("/playlists?playlistType=audio", 0, 500)["Metadata"] if m["ratingKey"] == pl] == ["Renamed?"]
assert ask("PUT", "%s?uri=%s" % (items, quote("server://other/x", safe="")))[0] == 400
smart = [m for m in get("/playlists?playlistType=audio", 0, 500)["Metadata"] if m.get("smart")][0]["ratingKey"]
assert ask("PUT", "/playlists/%s/items?uri=%s" % (smart, uri(songs[:1])))[0] == 400
assert "playlistItemID" not in get("/playlists/%s/items" % smart)["Metadata"][0]
assert ask("DELETE", "/playlists/%s" % pl)[0] == 204
assert ask("DELETE", "/playlists/%s" % pl)[0] == 404 and ask("GET", items)[0] == 404
print("ok    playlists: create, add, move, remove, rename, delete, smart and missing ones refused")

server.shutdown()
server.server_close()
