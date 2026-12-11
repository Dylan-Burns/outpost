# App Store pictures

`render.mjs` draws the App Store screenshots and the product page header from
captures of the app, in the site's own type (Archivo, Martian Mono, both in
`fonts/`, OFL). Output goes to `app/AppStore/screenshots/`:

| Folder | Size | For |
|---|---|---|
| `iphone-6.9/` | 1320 × 2868 | iPhone 6.9" (also scaled down for smaller iPhones) |
| `iphone-6.3/` | 1206 × 2622 | iPhone 6.3" |
| `ipad-13/` | 2064 × 2752 | iPad 13" |
| `mac/` | 2880 × 1800 | Mac |
| `header/` | 3840 × 1646 | Product page header (21:9); words inside Apple's safe area, 1646 × 661 at 1097, 493 |

Six pictures per device: the promise (when the world goes dark, information
is power), then the library, maps, the assistant, search, and what it does
not do (no account, no tracking, no signal).

## Remaking them

1. Captures, into one folder (`<p>` is `ip`, `pad` or `mac`):
   - `<p>-home.png`, `<p>-library.png`, `<p>-maps.png`, `<p>-search.png`: the
     app with the screenshot library (`ScreenshotSetupTests`, then rename the
     Outpost "Cabin Library" in its `state.json`), opened with
     `OUTPOST_START_PATH` (`/`, `/library`, `/maps`, `/search?q=purify+water`).
     iPhone 17 Pro Max and iPad Pro 13-inch (M5) simulators with
     `xcrun simctl status_bar … override --time 9:41`; the Mac app's window
     with `screencapture -l`.
   - `assist-ip.png` (1320 × 2691), `assist-pad.png` (2064 × 2704),
     `assist-mac.png` (2480 × 1664): the Assistant answering "How do I make
     water safe to drink?". Simulators cannot run models, so these come from
     the same library on a computer Outpost with Ollama, drawn by Chrome at
     the device's size, with "this computer" read as the device, as the app
     says it. `render.mjs` puts the device's own status bar or title bar on
     top.
2. `node app/AppStore/design/render.mjs <captures> <out>`
3. Remove alpha (App Store Connect refuses it), e.g. by redrawing each PNG
   into an RGB context, and copy into `app/AppStore/screenshots/`.
