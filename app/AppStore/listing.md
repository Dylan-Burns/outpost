# App Store listing (draft for the maintainer's approval)

Lengths are Apple's limits. Nothing here is live until it is entered in App Store Connect.

## Name (30)
Outpost

If taken: **Outpost Offline**.

## Subtitle (30)
Offline library, maps and help

## Category
Primary: **Reference**. Secondary: **Navigation**.

## Promotional text (170)
Keep Wikipedia, first-aid and survival manuals, street maps and an AI assistant on your iPhone, iPad or Mac, ready
for when there is no internet.

## Description (4000)
Outpost turns your iPhone, iPad or Mac into an offline library for emergencies and life off the grid. Choose what to
keep, let it download, and it all works with no signal at all.

WHAT YOU CAN KEEP
• Wikipedia, from a pocket reference to the whole encyclopedia with pictures
• First aid, field medicine and medicines references
• Water, food, shelter, knots, repair guides and homesteading
• Courses, books and reference works
• Street maps of the places you choose, from a town to a country
• An AI assistant that answers in plain words from your own library, and shows where each answer came from

MADE FOR WHEN THINGS GO WRONG
• Everything is on your device. No account, no sign-in, no tracking.
• Downloads continue while your phone is locked, and pick up where they stopped.
• Every file is checked before it is used.
• The assistant runs entirely on your device. For many emergencies it shows Outpost's own vetted notes, with
  where the advice comes from.
• Search everything at once, and open any ZIM archive you already have from Files.

Outpost starts with a selection sized to the space on your device. Add or remove subjects, maps and AI models at
any time.

Outpost is a reference, not a doctor. In an emergency, call your local emergency number first.

Outpost is free software. The library's archives come from Kiwix and their publishers, the maps from
OpenStreetMap contributors via Protomaps; each keeps its own licence.

## Keywords (100)
offline,wikipedia,first aid,survival,prepper,emergency,maps,kiwix,zim,off grid,library,medical,manual

## URLs
- Support: https://www.projectoutpost.org/support
- Privacy policy: https://www.projectoutpost.org/privacy
- Marketing: https://www.projectoutpost.org

(Both pages are on the `apple-app` branch; they are live once the site is deployed, B6.)

## Age rating
16+, as confirmed. The questionnaire answers that lead there:
- Medical or treatment information: **Frequent/Intense**: it is a first-aid and medical reference.
- Unrestricted web access: **No**. Pages are the person's own downloaded archives; links that leave open the
  system browser.
- User-generated content, chat with others: **No**.
- AI-generated content: **Yes**. The assistant is on the device, answers from the person's library, and shows its
  sources.
- Everything else (violence, sexual content, gambling and so on): **None**.

## App Privacy
**Data Not Collected.** The app's privacy manifest says the same (`app/Outpost/PrivacyInfo.xcprivacy`).

## Export compliance
The app uses only the system's encryption (HTTPS); `ITSAppUsesNonExemptEncryption` is NO in its Info.plist.

## Notes for App Review
Outpost downloads content the person chooses, from Kiwix's servers (ZIM archives), Protomaps (maps) and Hugging
Face (AI model files). The size of every download is shown before it starts (guideline 4.2.3). On first launch a
notice says Outpost is a reference, not a doctor, and to call the emergency number first (1.4.1). The assistant
runs entirely on the device and answers from the downloaded library; for common emergencies it shows Outpost's
own vetted notes with their sources.

To review quickly: on first launch, tap "I understand", keep the first selection (about the size of the space
shown), and tap Continue, then Start. The smallest titles arrive within a minute; then turn on
Airplane Mode and use Library, Search and Maps. The assistant needs its model file (about 1 GB) to download first.

## Screenshots
In `app/AppStore/screenshots/` (how they are made: `app/AppStore/design/README.md`). Six per device, in this
order: the promise, Library, Maps, Assistant, Search, and no account / no tracking. Upload under **App
Previews and Screenshots**:
- iPhone 6.9" display: `iphone-6.9/` (1320 × 2868); 6.3" display, if asked: `iphone-6.3/` (1206 × 2622)
- iPad 13" display: `ipad-13/` (2064 × 2752)
- Mac: `mac/` (2880 × 1800)

## Product page header (optional)
`header/header-3840x1646.png` (21:9): under **Header and Search Results**, Header. The words sit inside Apple's
safe area; the iPhone and Mac at the sides may be cropped on narrow screens.
