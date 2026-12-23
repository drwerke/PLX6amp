# Screenshots with invented content

`tools/demo_server.py` is a stand-in server with a made-up library (12 artists, 30 albums, 255 tracks, 4 playlists), covers
drawn in code and quiet synthetic FLAC audio. Use it so that no real artwork or title ends up in the pictures.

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

## Back to your server

Settings → **Change server** → tap your server's name under "Your servers". The demo queue is dropped and the Home reloads.
To remove the demo covers from the phone: Settings → Clear cache. Then stop the script with Ctrl+C.

If you had connected your own server with "Enter IP and port", enter its address again in the same way.
