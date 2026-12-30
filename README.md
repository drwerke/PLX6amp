# PLX6amp 0.7.0

**Unofficial, music-only client compatible with Plex Media Server, for iOS 6.**
Not affiliated with, endorsed or sponsored by Plex. Plex and Plexamp are trademarks of their respective owners.
No Plex logo or artwork is used: the look and the icons are original and drawn in code.

For iPhone 3GS / iPad and other armv7 devices on iOS 6, jailbroken with AppSync Unified. Free software.
Italian summary with the on-device test plan: [README.it.md](README.it.md).

## Screenshots

Taken on an iPhone 3GS and an iPad 4. Artists, albums and artwork are invented ([how they are made](docs/SCREENSHOTS.md)).

![Home and an album page on an iPad, with Now Playing and the queue on the right, in Italian](docs/screenshots/ipad.png)

![Home, Now Playing, timed lyrics and the queue on an iPhone](docs/screenshots/iphone-playing.png)

![Menu, albums, an album page and genres on an iPhone](docs/screenshots/iphone-library.png)

![Equalizer, history and statistics on an iPhone](docs/screenshots/iphone-more.png)

## Status

**0.7.0 is a pre-release.** It is developed on an iPhone 3GS with iOS 6.1.6; several features
have never been run on a device. "Host tests" means the C code passes `make test` against a local fake server.

Tried on the 3GS with 0.4.0 (OpenSSL 3.5.10):

- About 40 minutes of FLAC listening in the first session, mostly with the screen locked: automatic track changes, no
  interruptions, no errors, no crash.
- RAM 15-16.5 MB (17.2 MB with equaliser and crossfade); FLAC decoding 5-9% CPU depending on the track; equaliser about
  9% CPU (2.2% with ten bands since 0.6.0, measured with `make eqbench`: same output bit for bit).
- One crossfade, mixed in 245 ms, without interruptions.
- TLS: 70-98 ms for the first handshake on the local network, about 35 ms when resumed. `ssltest` (the check program of the OpenSSL recipe) gave the same
  results as on the computer (148 certificates, 8 TLS 1.3 connections).
- A track listened to once counts as one play on the server.

- Offline downloads: downloading, and listening without a network.

On an iPad 4 (iOS 6.1.3, armv7s) 0.4.0 has had one short session only: sign-in, local connection and playback, no crash.

Tried with earlier versions only: sign-in, original FLAC, library-wide shuffle, use away from home.

0.5.0 has been opened on the 3GS with FLAC playback and no crash; the history was checked against a real server. Lyrics,
statistics and the other new screens have been seen on the 3GS with the demonstration server only.

0.6.0 to 0.6.5 have been used for short sessions on the 3GS: the radio works on a real library, the prepared start of the
next track was used, a real server converted to MP3 and AAC at 320 and 192 kbps, no errors or crashes. RAM 15-17 MB. Consecutive FLAC tracks play without a gap, converted AAC tracks with a very short one.
Three tracks downloaded in AAC 256 (0.6.5) played without a network, with sound within 0.5 s at every start or jump,
and a jump lands at the right place.

The demonstration variant of the iPad layout of 0.7.0 went through its screens on an iPad 4 (iOS 6.1.3) without errors,
and the queue, the position bar and rotation were tried there by hand.

**Not confirmed on a device yet:** the full screen player, the whole rows of the queue in the iPad column, the
corrected alphabet index and ratings without a network (0.7.0), closing the app during an AAC download, crossfade and volume levelling with downloaded AAC, MP3 downloads made by earlier versions (0.6.5), going back to the local network during playback (0.6.4), the slow server notice and the prepared start with a server that really is slow (0.6.1), long listening with the radio, the new artist page (0.6.0), the NEON equaliser on
armv7s, the audio output picker (0.5.1), lyrics from a real server (how it answers is
partly an assumption), statistics on a real library, artwork swipe, download search, the message shown when play is pressed while
the server is still being searched, playlist editing, the alphabet index, Genres and Decades, volume
levelling, ratings, the sleep timer, and use
on a mobile network since 0.4.0.

## Features

- Sign-in with a code (plex.tv/link) or a local IP address; the server is remembered. At every network change it tries
  the local, remote and relay addresses in parallel, preferring the local ones, and keeps the queue.
- Home: rows of covers (recently added, recently played, most played, albums to rediscover, random albums, artists,
  playlists) and a button that shuffles the whole library. The last Home is kept on disk and shown at once.
- Songs: every track of the library, sorted by title, artist, date added or play count; playback continues down the list.
- Library-wide shuffle and artist shuffle: tracks are picked by random index and fetched in small blocks, without repeats
  until the list is exhausted, also with the screen locked.
- Queue: play now / next / add, reorder, remove, shuffle, repeat; queue and position are restored after a restart.
- Gapless consecutive FLAC, seeking, resume after a dropped connection; original MP3 and AAC played directly when the chosen
  quality allows it. Separate quality at home (default: original) and away (default: MP3 320).
- Offline downloads: albums, playlists, Favorites and single songs, original or 320 / 256 / 192 / 128 converted by the
  server in MP3 (default) or AAC, a choice separate from the one for listening (default 320), one file at a time, listening first, Wi-Fi only unless allowed, with a space limit (default 1 GB). A
  "Downloads" page works without a network; downloaded files are also used during normal listening. Plays made offline
  are reported later, once.
- Ten-band equaliser with presets, automatic preamp against clipping, heard at once. Crossfade between tracks (off by
  default, 2-12 s), never between consecutive tracks of an album heard in order.
- Volume levelling from the ReplayGain data of the files (off, per track, per album, automatic; preamp and level for
  untagged tracks). As long as no track with data has ever been met, nothing is turned down.
- iPad in landscape: menu, library and a column with "Now Playing" and the queue; from it, a full screen player with
  large artwork and lyrics. In portrait, the menu and the library with a mini player.
- Ratings given without a network are kept and sent at a later connection.
- Favorites (the server's star rating), sleep timer with a fade (15-60 minutes or end of the track), "Go to album /
  artist"; without the server, "Go to album" opens the downloaded album.
- Lyrics from the server's own files, timed or plain; no external services. Swipe the artwork for previous / next.
- Search in the downloads, also without a network.
- History of what was listened to, and statistics computed on the device; without access to the server's history, the most
  played tracks.
- AirPlay and Bluetooth output from "Now playing".
- Radio: endless playback of related tracks from a track, album, artist or genre, and optionally after the queue ends;
  without the server it uses the downloads.
- Artist pages with the most played tracks, biography and similar artists, from your server only.
- The start of the next track is prepared in advance (at most 512 KB, 1.5 MB with more memory; not on a mobile network;
  can be turned off).
- Conversions by the server in MP3 (default) or AAC, with fallback to MP3, chosen separately for listening and downloads.
- Artwork cache, lock screen artwork and controls, headset controls, playback reported to the server.
- English, Italian, French, Spanish and German, selectable in Settings. French, Spanish and German are machine translations
  not reviewed by native speakers.

### Browsing and playlists (not yet tried on a device)

- Alphabet index on the right of Artists, Albums and Songs sorted by title: the positions come from the server, and only
  the page you land on is loaded.
- Audio playlists can be created (from the queue), renamed, deleted, added to, trimmed and reordered. Smart playlists
  stay read-only. A downloaded playlist can be updated from its menu.
- Genres and Decades pages, each with its albums and a shuffle over their tracks.

## Build (Linux)

Needed: a Theos-style cross toolchain (`linux/iphone`), the iPhoneOS 9.3 SDK and OpenSSL 3.5 LTS built for armv7 and
armv7s. To prepare them inside this repository:

    tools/setup_toolchain.sh        # downloads about 150 MB, verifies, builds OpenSSL; into toolchain/
    make TC=toolchain ipa           # build/PLX6amp.ipa

OpenSSL is built with the recipe of [openssl-ios6](https://github.com/drwerke/openssl-ios6), at the full commit fixed in
`tools/openssl-ios6.pin`. The script fetches it with git into `toolchain/openssl-ios6`; with
`OPENSSL_IOS6_DIR=/folder` it uses a checkout of that commit that you already have, without fetching (this works for
`make test` and `make ssltest` too).

`TC` is the folder that holds them (default `../legacygram/toolchain`, a neighbouring checkout of the Legacygram project);
`SSL=` points to an OpenSSL folder (`include/`, `lib/`) somewhere else. The script was copied and adapted from Legacygram.
**The Apple SDK is not included** in this repository, and you are responsible for your right to use it.

    make check    # strings in all languages, armv7+armv7s, minos 6.0, symbols, signature, licence text, personal data
    make tools    # build/lginstall, the install helper

Tests on the computer (need `gcc`, `python3`, `perl`, `openssl` and `libFLAC.so`), with the same OpenSSL version built for
the computer:

    tools/openssl_ios6.sh host asan      # once
    make test                            # or HOSSL=/other/openssl/folder make test

Icons and launch images: `python3 -I tools/make_assets.py` (needs Pillow).

### OpenSSL

The normal build links **OpenSSL 3.5.10 LTS** (supported until 2030-04-08). `build.sh` of openssl-ios6 (profile `tls`)
builds it and its `check_symbols.sh` checks that it needs nothing newer than iOS 6. The default security level is 2: a server
with an RSA or DH key shorter than 2048 bits, or a certificate signed with SHA-1, is refused; TLS 1.2 is the minimum.
TLS 1.3 post-quantum groups are left out. clang 11 miscompiles part of it for armv7; the recipe turns off the two
compiler passes involved, and the Makefile does the same for the app. To check a build on a device: `make ssltest`
(`build/ssl3/ssltest`), run it there with `res/cacert.pem`, build the same program for the computer, and compare the
lines that start with "same":

    d=$(tools/openssl_ios6.sh dir); h=toolchain/ossl3-build/host/asan
    gcc -fsanitize=address -I$h/include -o build/ssltest_pc $d/tools/ssltest.c $h/libssl.a $h/libcrypto.a -lpthread -ldl

OpenSSL 1.1.1w, which is end of life, can still be used: `tools/setup_toolchain.sh --with-1.1.1`, then
`make TC=toolchain OSSL=1.1.1 ipa` (`build/ssl111/PLX6amp.ipa`). Tests accept a 1.1.1w built for the computer as `HOSSL`.

## Install

    make ipa tools
    tools/phone_install.sh root@DEVICE_ADDRESS

## Corresponding source

The normal build links OpenSSL 3.5.10 statically, so the corresponding source of a binary release is this repository
**plus**:

- OpenSSL 3.5.10, official release archive:
  https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz
  SHA-256 `809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03`;
- the recipe used to build it (scripts, options and the patch):
  https://github.com/drwerke/openssl-ios6 at the full commit written in `tools/openssl-ios6.pin` of this repository.

A build with `OSSL=1.1.1` links OpenSSL 1.1.1w instead:
https://github.com/openssl/openssl/releases/download/OpenSSL_1_1_1w/openssl-1.1.1w.tar.gz (SHA-256
`cf3098950cb4d853ad95c0841f1f9c6d3dc102dccfcacd521d93925208b76ac8`), built by `tools/setup_toolchain.sh --with-1.1.1`.

After linking, `tools/neutral_paths.py` overwrites any build folder path left in the binary, without changing lengths.
Whoever distributes a binary should offer the OpenSSL archive and the recipe at that commit next to it.

## Privacy

The diagnostics screen (always in English) contains no tokens, addresses, server names or titles.

## Known limits

- Smart playlists are read-only.
- Equaliser: fixed point in the audio callback, about 2.2% CPU with ten bands, measured on the 3GS (see Diagnostics).
- Crossfade: the end of a track is mixed in the buffer once the start of the next one has been decoded. It needs at
  least 4 s still to play at that moment and, for very short tracks, lasts at most half of the track; otherwise the tracks
  follow each other as usual. A change to the queue less than about half a second before a fade no longer affects it.
  It uses up to about 4 MB more memory for a few seconds.
- Downloads go on in the background while music plays; otherwise iOS 6 grants about 10 minutes and they then pause, also
  after the sleep timer has stopped the music.
- A converted download has no length and cannot resume. It is accepted only if the stream ends properly, contains whole
  MP3 or AAC (ADTS) frames and is not shorter than the track by more than about 2.5 s: a smaller cut would go unnoticed.
  An AAC that fails this check is downloaded once more, in MP3. That second attempt has only been
  tested on the computer: the server used for the tests on the 3GS always sent valid AAC.
- M4A originals are converted. A downloaded album, playlist or Favorites list does not follow later changes on its own
  (remove and download it again; playlists have "Update download"); there is one Favorites download per server. Downloads are kept when signing out. Offline plays
  reach the server with the time of the report.
- Output latency is not compensated: on AirPlay and Bluetooth the position and timed lyrics run ahead of the sound.
- The prepared start covers about 4 seconds of a typical FLAC, less than 2 of a high resolution one. It is not used for
  converted streams, M4A files, or files with a very large embedded cover.
- Converted AAC keeps the short silence added by the encoder at the start; HE-AAC is not handled.
- Seeking in an original FLAC takes about a second on the 3GS (0.9-1.4 s in four seeks on the local network) and
  downloads about 280 KB to find the place.
- Radio goes by the metadata of the library, not by the sound: with poor metadata it falls back to the same years, then to
  the whole library. Offline it only knows artists and albums. "Add to queue" goes after the tracks already prepared.
- Artist pages do not separate singles and compilations; "Most played" lists up to 100 tracks.
- Lyrics: at most 512 KB and 5000 lines, UTF-8 only.
- Statistics cover the last 10,000 plays on devices with 256 MB of memory, 50,000 on the others. Listening time is an
  estimate (plays times length). Plays made offline may be missing from the server's history.
- Download search finds a song by its album artist only if the album was downloaded.
- A rating given without the server is sent at the next connection, at the return to the app or with the next rating. Only
  the last one of a track is kept (at most 500), and it wins over a change made on the server meanwhile.
- "Go to artist" needs the server; "Go to album" without it only works if the whole album was downloaded.
- Volume levelling: converted streams of FLAC files read the tags with one or two small requests for the start of the
  original (at most 64 KiB each); at the very start of a playback the volume may move shortly after the first second.
  Converted streams of other formats have no data unless the server sends it (downloads also read MP3 originals).
  Loudness is never measured by the app.
- Gapless playback is guaranteed for FLAC; MP3 encoders leave a short silence.
- Seeking in an original MP3 or AAC goes through the server's MP3 conversion.
- Shuffle and Songs use positions in a server list: if the library changes while playing, a few tracks may be skipped or
  heard twice. A shuffle starts over after the whole library; an artist shuffle stops at the end unless "repeat all" is on.
- While shuffling a library, at most about 50 played tracks stay in the queue.
- "Albums to rediscover" means never played or not played for 90 days, taken from a random part of the oldest third.
- Sorting songs by artist relies on a server sort that has not been checked against a real server.
- Playback is reported with the timeline every 10 s plus an explicit "played" call; a track listened to once
  counts as one play.
- While waiting for the network with the screen locked iOS grants about 10 minutes at most.
- FLAC with more than 2 channels: only the first two. Output at 44.1 kHz, 16 bit, no dither.
- iOS 6 is end of life. So is OpenSSL 1.1.1, used only when asked for.

## Licence

GPL-3.0-or-later. OpenSSL 3.5 is Apache-2.0, compatible with it; an additional linking exception covers only builds
with OpenSSL 1.1.1. See [LICENSE](LICENSE), [LICENSE-EXCEPTION](LICENSE-EXCEPTION) and
[THIRD_PARTY.md](THIRD_PARTY.md). The same texts can be read in the app (Settings → Licences).
