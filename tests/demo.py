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

# lyrics: listed among the streams of the track (streamType 4), then fetched from their own address
seen = set()
for k in keys(get("%s/all?type=10&sort=addedAt" % S, 0, 12)):
    streams = get("/library/metadata/%s" % k)["Metadata"][0]["Media"][0]["Part"][0].get("Stream", [])
    for st in (s for s in streams if s["streamType"] == 4):
        with urlopen(BASE + st["key"], timeout=10) as r:
            body = r.read().decode("utf-8")
        assert {"lrc": "[00:", "xml": "<Line ", "txt": "Paper lanterns"}[st["format"]] in body, st["format"]
        seen.add(st["format"])
    if not streams:
        seen.add(None)
        assert ask("GET", "/library/streams/%s" % k)[0] == 404
assert seen == {"lrc", "xml", "txt", None}
print("ok    lyrics: LRC, XML and plain text streams, tracks without them")

# history: newest first, pages, one account on request, tracks removed from the library
H = "/status/sessions/history/all?sort=viewedAt:desc&librarySectionID=%s" % demo.SECTION
everyone = get(H, 0, 1000)["Metadata"]
mine = get(H + "&accountID=1", 0, 1000)["Metadata"]
assert [r["viewedAt"] for r in everyone] == sorted((r["viewedAt"] for r in everyone), reverse=True)
assert {r["accountID"] for r in everyone} == {1, 42} and {r["accountID"] for r in mine} == {1}
assert get(H, 200, 200)["Metadata"] == everyone[200:400]
wanted = [r.get("ratingKey") for r in mine[:100] if r.get("ratingKey")]
found = keys(get("/library/metadata/%s" % ",".join(wanted)))
assert found and set(found) < set(wanted)
assert any("ratingKey" not in r for r in mine) and ask("GET", "/library/metadata/1,2")[0] == 404
server.history = "shared"
assert {r["accountID"] for r in get(H + "&accountID=1", 0, 1000)["Metadata"]} == {42}
server.history = "denied"
assert ask("GET", H)[0] == 403
server.history = "owner"
print("ok    history: order, pages, accounts, removed tracks, refused")

# the screenshot tour (demo/MPDemo.m): its albums exist, the track it plays has timed lyrics, every picture can be drawn
for key in ("92000004", "92000005", "92000010", "92000013"):
    assert get("/library/metadata/%s" % key)["Metadata"][0]["type"] == "album"
    assert get("/library/metadata/%s/children" % key)["totalSize"] >= 7
playing = get("/library/metadata/92000004/children")["Metadata"][3]["ratingKey"]
streams = get("/library/metadata/%s" % playing)["Metadata"][0]["Media"][0]["Part"][0]["Stream"]
assert any(st["streamType"] == 4 and st["timed"] for st in streams)
pictures = [d.get("thumb") or d.get("composite") for d in
            server.library.albums + server.library.artists + server.library.playlists]
for thumb in pictures:
    with urlopen(BASE + "/photo/:/transcode?width=64&height=64&url=%s" % quote(thumb, safe=""), timeout=10) as r:
        assert r.read(4) == b"\x89PNG", thumb
assert all("Song" not in r["title"] for r in get(H + "&accountID=1", 0, 30)["Metadata"])
print("ok    screenshot tour: albums, lyrics, artwork, a tidy first screen of history")

server.shutdown()
server.server_close()
