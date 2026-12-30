# Screenshots with invented content

`tools/demo_server.py` is a stand-in server with a made-up library (12 artists, 30 albums, 255 tracks, 5 playlists, one of them smart), covers
drawn in code and quiet synthetic FLAC audio. Use it so that no real artwork or title ends up in the pictures.

## The automatic tour

`make demo` builds **PLX6amp Demo**, a variant that connects to the demo server by itself, walks through the screens, saves
each one as a PNG and shows a message when done. It installs beside the app and cannot reach its data: other identifier and
container, no Keychain calls at all, no requests to anything but the address given at build time. It is never published.

    python3 -I tools/demo_server.py --host 0.0.0.0          # leave it running
    make demo DEMO_URL=http://COMPUTER_ADDRESS:32480 tools  # DEMO_LANG=it for Italian pictures
    tools/demo_device.sh install root@DEVICE_ADDRESS

Turn on Do Not Disturb and open "PLX6amp Demo". Keep it in front with the screen unlocked until the message (a few
minutes; the audio is muted). Lay an iPad flat on a table: it takes every picture in landscape and then in portrait. In
landscape "Now Playing" and the queue are the column on the right, so there is no separate picture of the queue,
and the full screen player is photographed with them. Then:

    tools/demo_device.sh fetch root@DEVICE_ADDRESS          # into build/demo/shots-DATE, with tour.log
    python3 -I tools/make_screenshots.py build/demo/shots-DATE [OTHER_FOLDER]   # into docs/screenshots (needs Pillow)

Remove the variant by holding its icon and tapping the cross. The pictures are drawn by the app from its own windows,
without the status bar; if a control looks wrong in them (the equalizer switch is the one to check), build again with
`DEMO_CAPTURE=screen` to photograph the screen itself. The rest of this page is for taking pictures by hand.

## Start

    python3 -I tools/demo_server.py --host 0.0.0.0      # port 32480; --port to change it, Ctrl+C to stop

Find this computer's local address (`hostname -I`). The phone must be on the same network, and a firewall on the computer
must let the port through. Only clients with private addresses are answered. One line per request is printed, without
queries or headers (`--quiet` for none).

## Connect the phone

**Before you start:** switching server empties the current queue and forgets the chosen library. The account stays signed in.

1. Settings → **Change server**.
2. **Enter IP and port** (under "Without searching").
3. First field: the computer's address. Second field: **32480** (if left empty the app uses 32400). Tap **Connect**.
4. Settings → Audio quality: the quality **at home** must be **Original** (the default). The demo server cannot transcode:
   with an MP3 quality every track is skipped.
5. Before downloading anything: Settings → Downloads → quality **Original**, for the same reason.

Ratings set from the app are kept by the demo server until it is stopped; a few tracks start as favorites.

The connection is not encrypted and the app sends your account token to whatever server you enter; this one ignores it.

## Suggested pictures (Home button + Sleep button)

1. Home, top: shuffle button and "Recently added".
2. Home, scrolled down: artists and playlists.
3. Menu open.
4. Songs, sorted by title.
5. An album page ("Glasshouse Weather" has a very long track title).
6. An artist page.
7. Now Playing, after tapping a track.
8. The queue.
9. Search, for example "harbour" or "la".
10. Lock screen while playing.
11. Favorites (Home row, "See all").
12. Downloads, after downloading an album and a playlist.
13. Settings → Volume levelling; the sleep timer menu from Now Playing. The demo tracks carry no loudness data.

## Back to your server

Settings → **Change server** → tap your server's name under "Your servers". The demo queue is dropped and the Home reloads.
To remove the demo covers from the phone: Settings → Clear cache. Then stop the script with Ctrl+C.

If you had connected your own server with "Enter IP and port", enter its address again in the same way.
