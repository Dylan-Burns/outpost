# Blockers: things only you can clear

Updated as the app is built. Each item says what is waiting on you, what I did in the meantime, and what
to tell me (or do) to clear it. Tick the box when it is done.

## Open

- [x] **B1. Apple Developer Program membership** — done 2026-12-10: team `6T87NBPXL4` (individual, Dylan Burns),
  kept in `~/.config/outpost-release/apple-team` for the release script. Note: an individual account is the weaker
  position under App Store guideline 5.1.1(ix) for health apps (plan, 5.3).
  Was: (99 USD a year, developer.apple.com/programs).
  Needed for: running on a real iPhone or iPad for more than 7 days, the increased-memory entitlement,
  TestFlight, the App Store. Not needed for: the simulators and the Mac build, which is where I test.
  To clear: enrol, then tell me the Team ID (10 characters, in Membership details).
- [ ] **B2. Write to Kiwix about the licence** (plan 5.1). I have not sent anything in your name.
  A draft is in `app/README.md` under "Letter to Kiwix". You gave permission to send it from your Gmail, but
  the Gmail connector needs you to sign in again (run `/mcp`); I tried again overnight and it refused. Sign in
  and say "send it", or send the draft yourself, and paste the reply.
- [x] **B3. Measure the AI models on a real iPhone and iPad** — done on an iPhone 17 Pro Max 2026-12-10 (results
  in `app/README.md`); not yet on an iPad (plug one in and say, and I will run `ModelMeasurementTests` on it).
  Was: (plan, Task 15). Waiting on B1. The model runner
  passes its tests on the Mac with a 19 MB test model; how much memory each real model takes on a phone, and
  how fast it answers, can only be measured on one. Until then the wizard offers a phone only models whose
  stated memory, plus a quarter, fits what the phone gives the app. To clear: once B1 is done, tell me and
  plug in an iPhone (and an iPad if you have one); I will run the measurements and adjust the list.
- [x] **B4. An App Store Connect API key, for uploads** — done 2026-12-10: key UBTM64VS8F (team key) and its
  issuer, kept in `~/.config/outpost-release/` (`AuthKey_UBTM64VS8F.p8`, `app-store-connect`); checked against the
  API. Still to do once: create the app record (below, B7).
  Was: (plan, Task 22). Waiting on B1. `scripts/release-apple.sh`
  builds, signs and uploads the iPhone, iPad and Mac app to TestFlight; it needs a key so it can upload without a
  password. To clear: in App Store Connect, Users and Access, Integrations, App Store Connect API, make a key with
  the App Manager role; put the downloaded `AuthKey_<ID>.p8` in `~/.config/outpost-release/`; tell me the key ID
  and the issuer ID (both shown on that page). Also create the app record once: bundle ID `org.projectoutpost.app`,
  name "Outpost" (or another if that one is taken: tell me which).
- [ ] **B5. The App Store answers only you can give** — age rating 16+ confirmed 2026-12-10. A full draft of the
  listing (name, subtitle, description, keywords, category, privacy answers, review notes) is in
  `app/AppStore/listing.md`: read it and say what to change. (plan, 5.3). Waiting on B1. The age rating questionnaire
  (medical information: expect 16+), the privacy answers ("Data not collected"; the app's privacy manifest says
  the same), a support address (the site's `/support` page works), the privacy policy address
  (`https://www.projectoutpost.org/privacy`, live once the site is deployed), and the store listing text and
  screenshots. I can draft the listing and make the screenshots from the simulators: say so.
- [ ] **B6. Deploy the website** when you are ready for the new pages (`/privacy`, `/support`, and the Install
  page's app section) to be public. Nothing on the live site has changed. The catalog on this branch is signed
  with model files for the app (sequence 1796944386); deploying it is safe for every node in use (they ignore the
  new fields), but it is your call when, and only after the model eval (plan, Task 16) has decided which model
  files phones are offered: today the catalog offers all of them.
- [ ] **B7. Create the app record in App Store Connect** (once; a key cannot do this). In App Store Connect, Apps,
  press **+**, **New App**: platforms **iOS** and **macOS**, name **Outpost** (if taken, try "Outpost Offline" and
  tell me), primary language English (U.S.), bundle ID **org.projectoutpost.app** ("XC org projectoutpost app"),
  SKU **outpost**, full access. Then I can upload the first build to TestFlight.
- [ ] **B8. Let codesign use the new Apple Distribution key (one click, needs your Mac password).** Overnight I made
  an Apple Distribution certificate for your team (`844WWRMG4W`, through the App Store Connect API, since your
  key's role cannot use Xcode's cloud signing) and an App Store profile ("Outpost App Store (iOS)"), and put the
  certificate and its key in your login keychain, and likewise a Mac Installer Distribution certificate
  (`266FJVLKD8`) and a Mac App Store profile ("Outpost App Store (Mac)"). `scripts/release-apple.sh` now signs
  its exports with these by hand. The first time it runs, macOS asks once:
  "codesign wants to sign using key … in your keychain". Enter your Mac password and click **Always Allow**, and
  later releases will not ask again. (A test export overnight stopped at that dialog; I ended it, since its
  build predated the last fixes.)
- [ ] **B9. Mac screenshots and the Mac test rerun (two dialogs on the Mac).** The screen is unlocked, but two
  dialogs are open in front of everything, and the Mac app under test cannot start past them ("The test runner
  hung before establishing connection"):
  1. "codesign wants to access key "dist" in your keychain". It is left over from the App Store export I stopped
     overnight. Click **Deny** (nothing is waiting for it now; the real release run will ask again, see B8).
  2. A macOS "Open Anyway / Don't Open" prompt behind it. Click **Open Anyway** if it names Outpost or its test
     runner.
  Then I rerun `scripts/test-apple.sh mac` (it passed 66/0 before the library-address fix) and make the Mac App
  Store screenshots (2880×1800) with `ScreenshotSetupTests`, as for the iPhone and iPad.

