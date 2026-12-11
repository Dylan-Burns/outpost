# Outpost for iPhone, iPad and Mac

The Apple app: the node (`../node`) built into an app, with the library engine, the map cutter and the
assistant's model runner inside it. The plan is `../docs/plans/2026-12-10-apple-app.md`. Things waiting on
the maintainer are in `BLOCKERS.md`.

## Licence

Everything in this folder, and the app as shipped, is licensed GPL-3.0-or-later (`LICENSE`), because the app
links libkiwix (GPL-3.0), libzim (GPL-2.0-or-later) and Xapian (GPL-2.0-or-later). The node it contains
stays Apache-2.0 and may be used under that licence on its own. The app also contains llama.cpp (MIT) and
go-pmtiles (BSD-3-Clause).

## Letter to Kiwix (not yet sent)

To: contact@kiwix.org
Subject: A GPLv3 app that links CoreKiwix, on the App Store

Hello,

I maintain Outpost (https://projectoutpost.org, source at https://github.com/Dylan-Burns/outpost), a free
offline library for emergency preparedness that serves ZIM archives with kiwix-serve on a computer the
owner already has. I am building an app for iPhone, iPad and Mac so that people with only a phone can use
it. The app links your CoreKiwix.xcframework (libkiwix and libzim) and runs kiwix::Server on a loopback
address inside the app.

The app's source is public and licensed GPL-3.0-or-later, and it credits Kiwix, openZIM and Xapian. Before
I submit it to the App Store I would like to ask whether Kiwix has any objection to a third-party GPLv3 app
that links CoreKiwix being distributed there, as your own app is. If there is a condition you would like
met (wording of the credit, a link, anything else), I will meet it.

Thank you for Kiwix. Outpost would not exist without it.

Dylan Burns

## Kiwix's reply

None yet.

## Build

`../scripts/build-apple.sh` builds the node as a framework, fetches the pinned Kiwix and llama.cpp
frameworks, and generates the Xcode project. Then open `Outpost.xcodeproj`.

## Tests

```
scripts/build-apple.sh
scripts/test-apple.sh                 # iPhone and iPad simulators and this Mac
scripts/test-apple.sh mac             # one of them
```

`scripts/test-apple.sh` serves a small signed Outpost world on this machine (`node/mobile/cmd/apple-fixture`:
a catalog signed with a key made for the run, one archive, a planet map to cut from, and the 19 MB test model)
and runs `EndToEndTests`: a first run, the downloads, the internet going away, search, the reader, the map, an
assistant answer (on the Mac and devices; the simulator has no llama.cpp), and starting again offline. The app
trusts a test key only in debug builds.

`MilestoneTests` downloads about 60 MB, so it runs only with `TEST_RUNNER_OUTPOST_NETWORK_TESTS=1`.

Keep Xcode's build products out of a folder synced by iCloud Drive (for example with
`-derivedDataPath /tmp/outpost-dd`): XCTest reads the test objects back to report a failure, and on a synced
folder that read can wait forever, so a failing test hangs instead of failing.

## Milestones

**M1, the library and the map on the device** (plan, Task 11). 2026-12-10, by `MilestoneTests` in the iPhone 17
simulator (iOS 26.5) and on an Intel Mac (macOS 26): the Water Treatment Library (21 MB) and the world map
(45 MB, cut inside the app from the Protomaps planet build) downloaded and were checked; the library opened
the archive; a search found its home page; the reader showed it with the reader's pass; the map file served
range requests. On a physical iPhone, 2026-12-10: an iPhone 17 Pro Max (iPhone18,2) on iOS 26.6.1, signed with the
maintainer's team; the whole suite passed there (53 tests, the milestone over the phone's own internet
connection, llama.cpp's test model answering on the device).

## The assistant's models on a phone

Measured 2026-12-10 by `ModelMeasurementTests` on an iPhone 17 Pro Max (iOS 26.6.1), each model loaded with the
8,192-token context answers use. The app is allowed 6.4 GB there; the model files are memory-mapped, so most of
a file does not count against that.

| Model | File | Memory used | Load | First words | Speed |
|---|---|---|---|---|---|
| Qwen3 1.7B | 1.11 GB | 1.0 GB | 1.0 s | 0.1 s | 54 pieces/s |
| Llama 3.2 3B | 2.02 GB | 1.0 GB | 2.0 s | 0.2 s | 30 pieces/s |
| Phi-4 mini | 2.49 GB | 1.1 GB | 0.3 s | 0.3 s | 24 pieces/s |
| Gemma 3 4B | 2.49 GB | 1.2 GB | 2.2 s | 0.3 s | 23 pieces/s |

So on a device the wizard sizes a model by its file (`catalog.FitsDevice`: the file plus a quarter, within four
fifths of what the app may use), not by the memory Ollama needs on a computer. All four are offered on that
phone; the 8B and 12B models are not.

