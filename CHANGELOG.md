# Changelog

## 0.7.0 (2026-12-30, pre-release)

The demonstration variant of the new iPad layout went through its screens on an iPad 4 (iOS 6.1.3) without errors, and
the queue, the position bar and rotation were tried there by hand. Not tried on a device yet: the full screen player, the
whole rows of the queue, the corrected alphabet index and ratings without a network.

- iPad in landscape: menu, library and a column with "Now Playing" (artwork, position bar, controls, lyrics) and the
  queue, in place of the mini player. Portrait and iPhone are arranged as before.
- iPad in landscape: a full screen player with large artwork and lyrics readable from a distance, opened from the column.
  Turning the iPad to portrait closes it.
- Ratings given without a network are saved and sent at a later connection, instead of being refused.
- Downloaded tracks keep the rating the server has, not only the one they had when downloaded.
- Songs: the alphabet index no longer covers "Shuffle play" and the sort buttons.

## 0.6.5 (2026-12-29, pre-release)

Tried briefly on an iPhone 3GS: a real server converted three FLAC tracks to AAC 256 for download, and they played without
a network. 14 starts and jumps gave sound within 0.5 s, without errors or interruptions. Later confirmed there: a jump in
a downloaded AAC lands at the right place.

- Downloads that the server converts can be MP3 (default) or AAC, with a setting of their own in the download settings.
  It applies to new downloads; those saved or queued keep their format. If the server refuses AAC or what arrives is not
  a complete AAC file, the track is downloaded in MP3.
- Downloaded AAC files are checked frame by frame and seeking in them starts at the right place, as with MP3.
- The player shows what a downloaded conversion is ("AAC 256 from downloads"), not the format it was converted from.
- Going back to 0.6.4 keeps every download; AAC ones still play, with slower seeking.

## 0.6.4 (2026-12-24, pre-release)

Tried on an iPhone 3GS away from home: connected 1.5 s after the search began (10 to 65 s with 0.6.3 before the remote
address was even tried). Turning Wi-Fi off and on during playback and the lock screen position were checked too.

- The addresses of the server are tried in parallel, local ones preferred, and the one that worked last goes first. A
  server with many network cards made connecting away from home take up to a minute.
- A network change cancels the running search at once. If a better route answers later it is used from the next track.
- The position on the lock screen and on Bluetooth devices starts with the sound, not with the tap.
- Diagnostics: one line for every search, with its time and the number of attempts.

## 0.6.3 (2026-12-24, pre-release)

Tried on an iPhone 3GS on the local network: sound after 0.9-1.4 s in four seeks (0.8-6.4 s in four with 0.6.1).

- Seeking in a streamed FLAC takes fewer requests: the place is found in one or a few reads and the connection is reused.
- Diagnostics: requests, KB and time of every seek.

## 0.6.2 (2026-12-24, pre-release)

Tried briefly on an iPhone 3GS: a real server converted to AAC at 320 and 192 kbps and the phone played it.

- Settings: compressed format, MP3 (default) or AAC, used when the server converts. If the server cannot send AAC the app
  asks for MP3. Downloads stay MP3.
- New 256 kbps quality, for listening and for downloads.

## 0.6.1 (2026-12-24, not released on its own)

Tried briefly on an iPhone 3GS, without crashes or interruptions.

- "Prepare the next track" (on by default): its first seconds are fetched in advance, so that "next" starts even when the
  server is busy. At most 512 KB of memory, 1.5 MB on devices with more; original files only, never on a mobile network.
- "The server is responding slowly…" after 5 seconds without sound.
- Fixed: the format shown is that of the track being heard, not what the quality setting would give now.
- Diagnostics: time to the first sound, server answer time, late audio callbacks, buffer underruns of the whole session.
- Alphabet index: one request less.

## 0.6.0 (2026-12-24, pre-release)

On a device this version has only been opened briefly on an iPhone 3GS: the radio started from a real library, no crash.

- Radio from a track, album, artist or genre: related tracks without end, chosen from genres, styles, moods, similar
  artists, years and ratings. No Plex Pass needed. "Continue with radio" (off by default) goes on after the queue ends.
- Artist page: photo, genres, country, Play, Shuffle and Radio, most played tracks, albums newest first, biography,
  similar artists in the library.
- Equaliser: NEON code, same output bit for bit with much less CPU. Measured on the 3GS with `make eqbench`: ten bands
  from 8.5% to 2.2%, five from 4.7% to 1.4%.
- Demonstration server: tags, similar artists, biographies, `--poor` for a library without metadata.

## 0.5.1 (2026-12-24, pre-release)

- Audio output picker (AirPlay, Bluetooth) in "Now playing"; iOS shows it only when there is another output. Compiled only.
- Fixed: music no longer resumes on the speaker if the output in use disappears during a call or an alarm.
- Screenshots in the README, taken on an iPhone 3GS by a separate demo build (`make demo`) with an invented library.

## 0.5.0 (2026-12-24, pre-release)

The C code behind the new screens passes the host tests. On a device (iPhone 3GS) this version has only been opened for
about a minute, without crashes; the new features are not confirmed yet.

- Lyrics in "Now playing", from the server only (LRC or plain text): the current line is highlighted and followed, a tap on
  a line seeks there. Kept with the downloads, whose format does not change.
- Swipe the artwork to change track.
- Search in the downloads (artists, albums, playlists, songs), ignoring case and accents; "Search" shows these results
  when the server cannot be reached.
- History: plays by day, and statistics (7 days, 30 days, 12 months, all time) from the server's history.
- Without the server, a downloaded track whose file is missing is skipped.
- Demonstration server: lyrics and playback history.
- The recipe that builds OpenSSL 3.5 is no longer copied here: it comes from
  [openssl-ios6](https://github.com/drwerke/openssl-ios6) at the commit fixed in `tools/openssl-ios6.pin`
  (`tools/openssl_ios6.sh`; `OPENSSL_IOS6_DIR` for a local copy). `tools/openssl3/` and `tools/ssltest.c` are gone.
- The library for the tests on the computer is now built with `tools/openssl_ios6.sh host asan`, in
  `toolchain/ossl3-build/host/asan`.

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
