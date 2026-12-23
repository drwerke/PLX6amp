# PLX6amp 0.2.0

**Unofficial, music-only client compatible with Plex Media Server, for iOS 6.**
Not affiliated with, endorsed or sponsored by Plex. Plex and Plexamp are trademarks of their respective owners.
No Plex logo or artwork is used: the look and the icons are original and drawn in code.

For iPhone 3GS / iPad and other armv7 devices on iOS 6, jailbroken with AppSync Unified. Free software.
Italian summary with the on-device test plan: [README.it.md](README.it.md).

*Screenshots: to be added.*

## Status

Developed on an iPhone 3GS with iOS 6.1.6. "Host tests" means the C code passes `make test` against a local fake server.

| | |
|---|---|
| Sign-in, server discovery, browsing, original FLAC, background playback | Used on the 3GS (about 3-5% CPU for FLAC decoding, 18 MB of RAM) |
| Library-wide shuffle, automatic track change with the app in the background | Used on the 3GS |
| Away from home | Used on the 3GS with an earlier test build |
| MP3 conversion by the server | Used on the 3GS with an earlier build; the request was rewritten in 0.2.0 and has not been retried |
| Songs list, artist shuffle, original MP3 / AAC, languages other than Italian | Host tests or compiled only |
| iPad | Never tried |

## Features

- Sign-in with a code (plex.tv/link) or a local IP address; the server is remembered. At every network change it tries the
  local, then the remote, then the relay connection, keeping the queue.
- Home: rows of covers (recently added, recently played, most played, albums to rediscover, random albums, artists,
  playlists) and a button that shuffles the whole library. The last Home is kept on disk and shown at once.
- Songs: every track of the library, sorted by title, artist, date added or play count; playback continues down the list.
- Library-wide shuffle and artist shuffle: tracks are picked by random index and fetched in small blocks, without repeats
  until the list is exhausted, also with the screen locked.
- Queue: play now / next / add, reorder, remove, shuffle, repeat; queue and position are restored after a restart.
- Gapless consecutive FLAC, seeking, resume after a dropped connection; original MP3 and AAC played directly when the chosen
  quality allows it. Separate quality at home (default: original) and away (default: MP3 320).
- Artwork cache, lock screen artwork and controls, headset controls, playback reported to the server.
- English, Italian, French, Spanish and German, selectable in Settings. French, Spanish and German are machine translations
  not reviewed by native speakers.

## Build (Linux)

Needed: a Theos-style cross toolchain (`linux/iphone`), the iPhoneOS 9.3 SDK and OpenSSL 1.1.1w built for armv7 and armv7s,
all in one folder, `TC` (default `../legacygram/toolchain`, a neighbouring checkout of the Legacygram project). To prepare
them inside this repository:

    tools/setup_toolchain.sh        # downloads and verifies about 100 MB into toolchain/
    make TC=toolchain ipa           # build/PLX6amp.ipa

The script was copied and adapted from Legacygram; this adapted copy has not been run yet. **The Apple SDK is not included**
in this repository, and you are responsible for your right to use it.

    make check    # strings in all languages, armv7+armv7s, minos 6.0, symbols, signature, Info.plist, personal data
    make tools    # build/lginstall, the install helper

Tests on the computer (need `gcc`, `python3`, `openssl`, `libFLAC.so` and OpenSSL 1.1.1w built for the computer):

    HOSSL=/path/to/openssl-1.1.1w tests/run.sh

Icons and launch images: `python3 -I tools/make_assets.py` (needs Pillow).

## Install

    make ipa tools
    tools/phone_install.sh root@DEVICE_ADDRESS

## Corresponding source

The app links OpenSSL 1.1.1w statically, so the corresponding source of a binary release is this repository **plus**:

- OpenSSL 1.1.1w, official release archive:
  https://github.com/openssl/openssl/releases/download/OpenSSL_1_1_1w/openssl-1.1.1w.tar.gz
  SHA-256 `cf3098950cb4d853ad95c0841f1f9c6d3dc102dccfcacd521d93925208b76ac8`;
- the way the libraries are built: `tools/setup_toolchain.sh` (Configure `ios-cross no-shared no-tests no-ui-console no-dso
  no-ssl3 no-comp`, then `libcrypto.a` and `libssl.a`).

After linking, `tools/neutral_paths.py` overwrites the build folder paths that OpenSSL embeds, without changing lengths.
Whoever distributes a binary should offer the OpenSSL archive next to it.

## Privacy

The diagnostics screen (always in English) contains no tokens, addresses, server names or titles.

## Known limits

- No alphabet index, offline downloads, equaliser, crossfade, lyrics or radio; playlists are read-only.
- Gapless playback is guaranteed for FLAC; MP3 encoders leave a short silence.
- Seeking in an original MP3 or AAC goes through the server's MP3 conversion.
- Shuffle and Songs use positions in a server list: if the library changes while playing, a few tracks may be skipped or
  heard twice. A shuffle starts over after the whole library; an artist shuffle stops at the end unless "repeat all" is on.
- While shuffling a library, at most about 50 played tracks stay in the queue.
- "Albums to rediscover" means never played or not played for 90 days, taken from a random part of the oldest third.
- Sorting songs by artist relies on a server sort that has not been checked against a real server.
- Playback is reported with the timeline every 10 s plus an explicit "played" call: whether the server counts a track
  twice has not been verified for music.
- While waiting for the network with the screen locked iOS grants about 10 minutes at most.
- FLAC with more than 2 channels: only the first two. Output at 44.1 kHz, 16 bit, no dither.
- OpenSSL 1.1.1 is end of life, and so is iOS 6.

## Licence

GPL-3.0-or-later with an OpenSSL linking exception: see [LICENSE](LICENSE), [LICENSE-EXCEPTION](LICENSE-EXCEPTION) and
[THIRD_PARTY.md](THIRD_PARTY.md). The same texts can be read in the app (Settings → Licences).
