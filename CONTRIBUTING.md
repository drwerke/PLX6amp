# Contributing

- Contributions come under GPL-3.0-or-later with the OpenSSL exception. Start new files with the SPDX line and
  `Copyright (C) 2026 PLX6amp contributors`. Files taken from other projects keep their notices; add a dated note if changed.
- Everything in the repository is in English. Diagnostics messages stay in English and never contain tokens, addresses,
  names or titles. Do not add personal data: `make check` looks for it.
- Never disable TLS verification; no locks, allocations or Objective-C in the audio callback; nothing newer than iOS 6
  without a runtime check.
- Before sending a change: `make check` and `tests/run.sh` (the README says how to get the libraries). Say what was only compiled.

## Strings and languages

No visible text in the code: use `L(@"key")`, or `MPPlural(@"key", n)` with `key.one` / `key.other` forms. English
(`res/en.lproj`) is the reference and the fallback. `python3 tools/lint_strings.py --strict` (part of `make check`) rejects
missing or unused keys, different placeholders and hardcoded text.

To add a language: `python3 tools/new_language.py nl` creates `res/nl.lproj/Localizable.strings` with empty values and adds it
to `app/Info.plist`; fill in the values, run the lint, and check long texts on a 320-point screen. State in the file header
whether a native speaker has reviewed it.
