# Blockers: things only you can clear

Updated as the app is built. Each item says what is waiting on you, what I did in the meantime, and what
to tell me (or do) to clear it. Tick the box when it is done.

## Open

- [ ] **B1. Apple Developer Program membership** (99 USD a year, developer.apple.com/programs).
  Needed for: running on a real iPhone or iPad for more than 7 days, the increased-memory entitlement,
  TestFlight, the App Store. Not needed for: the simulators and the Mac build, which is where I test.
  To clear: enrol, then tell me the Team ID (10 characters, in Membership details).
- [ ] **B2. Write to Kiwix about the licence** (plan 5.1). I have not sent anything in your name.
  A draft is in `app/README.md` under "Letter to Kiwix". To clear: send it (or tell me to), and paste the reply.
- [ ] **B3. Measure the AI models on a real iPhone and iPad** (plan, Task 15). Waiting on B1. The model runner
  passes its tests on the Mac with a 19 MB test model; how much memory each real model takes on a phone, and
  how fast it answers, can only be measured on one. Until then the wizard offers a phone only models whose
  stated memory, plus a quarter, fits what the phone gives the app. To clear: once B1 is done, tell me and
  plug in an iPhone (and an iPad if you have one); I will run the measurements and adjust the list.

