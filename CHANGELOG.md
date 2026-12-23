# Changelog

## 0.4.0 (2026-12-24, pre-release)

Includes everything listed under 0.3.0, which was never published. Tried on an iPhone 3GS with iOS 6.1.6; downloads,
playlist editing, the index, genres and decades and several other features are not yet tried on a device (see the README).

- TLS with OpenSSL 3.5 LTS (3.5.10); 1.1.1w only with `make OSSL=1.1.1`.
- Workaround for a clang 11 bug on armv7: its last scheduling pass swapped a store and a load of the same address
  (crash at the first TLS connection; see `tools/openssl3/90-ios6.conf`). `tools/ssltest.c` checks the library on the phone.
- With the screen locked iOS 6 may not report the app as being in the background: covers no longer pile up in memory
  (checked on the phone), downloads should no longer stop without music (not tried yet).
- Diagnostics: TLS library version at launch, number and duration of TLS handshakes.
- Alphabet index in Artists, Albums and Songs by title, jumping to the right page without loading the ones before.
- Editing of audio playlists: create, rename, delete, add a song, album or the queue, remove, reorder. Smart playlists
  are read-only. "Update download" for downloaded playlists.
- Genres and Decades: albums of each, and shuffle over their tracks.
- Demonstration server: first characters, playlist changes, genre and decade filters, one smart playlist.
- Ten-band equaliser (31 Hz - 16 kHz, +-12 dB) with presets and a custom setting, automatic preamp and soft limiter.
  Changes are heard at once, without clicks; switched off or flat, the audio is bit-identical to before.
- Crossfade (off by default, 2-12 s), equal power, each track keeping its levelling gain. Not between consecutive
  tracks of an album heard in order, not with repeat one, not at the end of the queue; skipped when the network is slow.
- Diagnostics report the equaliser's CPU apart from the decoder's, and the crossfades mixed.
- Pressing play while the app is still looking for the server says so, instead of "Server unreachable"; the latter
  appears only if the search fails.
- Lock screen covers no longer fill the memory cache during long background playback; smaller cache on the 3GS.

## 0.3.0 (never published; included in 0.4.0)

- Offline downloads: albums, playlists, Favorites and single songs, original or MP3 converted by the server; a
  "Downloads" page that works without a network; plays made offline reported later.
- Volume levelling from ReplayGain data (off, per track, per album, automatic). Until a track with data has been met,
  untagged tracks are not turned down. Downloaded files keep the values of the original.
- Favorites (the server's star rating), sleep timer with a fade, "Go to album / artist" (the downloaded album when
  offline).
- The demo server answers ratings and the Favorites filter.

## 0.2.0 (2026-12-23)

- Home with rows of covers, "See all", a disk cache and a library-wide shuffle button.
- Songs list with four sort orders; shuffle on the artist page.
- Library-wide shuffle without repeats, refilled during playback.
- English, French, Spanish and German added (English is now the base language); language setting.
- `tools/demo_server.py`: invented library for screenshots (`docs/SCREENSHOTS.md`).
- Licences screens; repository translated to English; build paths removed from the binary.

## 0.1.0

First version: sign-in, browsing, search, queue, FLAC / MP3 / AAC playback, lock screen, quality settings.
