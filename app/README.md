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
