// Makes the App Store pictures from captures of the app:
//   node app/AppStore/design/render.mjs <captures dir> <output dir>
// The captures are named as in captures.md. Each picture is HTML in the
// site's own type (Archivo, Martian Mono), drawn by headless Chrome at the
// exact size App Store Connect asks for. Alpha is removed afterwards
// (App Store Connect refuses it); see README.md.
import { spawn } from "node:child_process";
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const [, , capDir, outDir] = process.argv;
if (!capDir || !outDir) throw new Error("usage: render.mjs <captures dir> <output dir>");
const cap = (f) => "file://" + path.resolve(capDir, f);
const font = (f) => "file://" + path.join(here, "fonts", f);

// --- the words -----------------------------------------------------------------
// One idea per picture; the first three carry the app in search results.
const SLIDES = [
  {
    id: "1-dark",
    chips: [["Internet", "Down", "red"], ["Library", "Open"]],
    title: ["When the world", "goes dark,", "information", "is power."],
    sub: { phone: "Wikipedia, medical guides, maps and an AI assistant, kept on your iPhone. No signal needed.", pad: "Wikipedia, medical guides, maps and an AI assistant, kept on your iPad. No signal needed.", mac: "Wikipedia, medical guides, maps and an AI assistant, kept on your Mac. No internet needed." },
    shot: "home",
  },
  {
    id: "2-library",
    kicker: "01 // Library",
    title: ["A whole library.", "Offline."],
    sub: { all: "Wikipedia, first aid, survival, repair and cooking guides. Choose what to keep; it checks every file." },
    shot: "library",
  },
  {
    id: "3-maps",
    kicker: "02 // Maps",
    title: ["Maps that", "work with", "no signal."],
    sub: { all: "Street maps of the places you choose, from a town to a whole country, drawn on the device." },
    shot: "maps",
  },
  {
    id: "4-assistant",
    kicker: "03 // Assistant",
    title: ["Ask. It answers", "from your", "own library."],
    sub: { phone: "An AI assistant that runs entirely on your iPhone, and shows where every answer comes from.", pad: "An AI assistant that runs entirely on your iPad, and shows where every answer comes from.", mac: "An AI assistant that runs entirely on your Mac, and shows where every answer comes from." },
    shot: "assist",
  },
  {
    id: "5-search",
    kicker: "04 // Search",
    title: ["Search every", "book at once."],
    sub: { all: "One search box across everything you keep, with the passage that matched." },
    shot: "search",
  },
  {
    id: "6-yours",
    kicker: "05 // Yours",
    title: ["No account.", "No tracking.", "No signal."],
    sub: { phone: "Everything stays on your iPhone. Free, with no ads and nothing to sign up for.", pad: "Everything stays on your iPad. Free, with no ads and nothing to sign up for.", mac: "Everything stays on your Mac. Free, with no ads and nothing to sign up for." },
    facts: [["90", "titles"], ["312", "maps"], ["7", "AI models"]],
  },
];

// --- the sizes ----------------------------------------------------------------
const SIZES = {
  "iphone-6.9": { w: 1320, h: 2868, kind: "phone", cap: "ip" },
  "iphone-6.3": { w: 1206, h: 2622, kind: "phone", cap: "ip" },
  "ipad-13": { w: 2064, h: 2752, kind: "pad", cap: "pad" },
  mac: { w: 2880, h: 1800, kind: "mac", cap: "mac" },
};

const CSS = `
@font-face { font-family: Archivo; src: url(${font("archivo-latin-YIKP7N7V.woff2")}) format("woff2"); font-weight: 100 900; font-stretch: 62% 125%; }
@font-face { font-family: Mono; src: url(${font("martian-mono-latin-CET7WTSP.woff2")}) format("woff2"); font-weight: 100 800; font-stretch: 75% 112.5%; }
* { box-sizing: border-box; margin: 0; padding: 0; }
html, body { width: var(--w); height: var(--h); background: #000; overflow: hidden; }
body { position: relative; color: #fff; font-family: Archivo, sans-serif; }
.u { --u: calc(var(--w) / 1320); }
/* The dot-matrix horizon behind everything, as on projectoutpost.org. */
.globe { position: absolute; left: 50%; width: calc(var(--gs) * 1px); height: calc(var(--gs) * 1px); transform: translateX(-50%); top: calc(var(--gy) * 1px); border-radius: 50%;
  background-image: radial-gradient(circle, rgba(255,255,255,.55) 0 calc(var(--dot) * 1px), transparent calc(var(--dot) * 1px + .5px));
  background-size: calc(var(--gap) * 1px) calc(var(--gap) * 1px);
  -webkit-mask-image: radial-gradient(circle at 50% 50%, #000 0 30%, rgba(0,0,0,.55) 48%, transparent 70%);
  mask-image: radial-gradient(circle at 50% 50%, #000 0 30%, rgba(0,0,0,.55) 48%, transparent 70%); opacity: .8; }
.rim { position: absolute; left: 50%; transform: translateX(-50%); top: calc(var(--gy) * 1px); width: calc(var(--gs) * 1px); height: calc(var(--gs) * 1px); border-radius: 50%; border: calc(var(--line) * 1px) solid rgba(255,255,255,.32); }
.orbit { position: absolute; left: 50%; top: calc(var(--gy) * 1px); width: calc(var(--gs) * 1px); height: calc(var(--gs) * 1px); border-radius: 50%; border: calc(var(--line) * 1.4px) solid rgba(34,139,74,.9); border-color: rgba(34,139,74,.9) transparent transparent transparent; }
.label { font-family: Mono, monospace; text-transform: uppercase; letter-spacing: .14em; font-weight: 500; }
.chips { display: flex; gap: calc(var(--s) * 34px); align-items: center; }
.chip { display: inline-flex; align-items: center; gap: calc(var(--s) * 14px); font-size: calc(var(--s) * 30px); color: #cfcfcf; }
.chip b { font-weight: 600; padding: calc(var(--s) * 6px) calc(var(--s) * 14px); border: calc(var(--s) * 2px) solid #fff; color: #fff; }
.chip b.red { border-color: #d23c3c; color: #ff6b6b; background: rgba(210,60,60,.12); }
.kicker { font-size: calc(var(--s) * 32px); color: #9a9a9a; }
.kicker::before { content: ""; display: inline-block; width: calc(var(--s) * 18px); height: calc(var(--s) * 18px); background: rgb(34,139,74); margin-right: calc(var(--s) * 18px); vertical-align: middle; transform: translateY(-.1em); }
h1 { font-weight: 900; font-stretch: 125%; text-transform: uppercase; line-height: .92; letter-spacing: -.005em; }
h1 span { display: block; white-space: nowrap; width: fit-content; }
.sub { color: #b9b9b9; font-weight: 400; line-height: 1.35; }
.facts { display: flex; gap: calc(var(--s) * 70px); }
.facts div { border-top: calc(var(--s) * 3px) solid #fff; padding-top: calc(var(--s) * 22px); }
.facts strong { display: block; font-weight: 900; font-stretch: 125%; font-size: calc(var(--s) * 120px); line-height: 1; }
.facts span { white-space: nowrap; font-family: Mono, monospace; text-transform: uppercase; letter-spacing: .14em; font-size: calc(var(--s) * 28px); color: #a5a5a5; }
.mark { display: inline-flex; align-items: center; gap: calc(var(--s) * 22px); font-weight: 900; font-stretch: 125%; letter-spacing: .08em; }
.mark svg { height: 1em; width: auto; }
/* Devices */
.phone { position: absolute; border-radius: calc(var(--pw) * .135px); background: linear-gradient(145deg, #3a3a3c, #121214 45%, #2a2a2c); padding: calc(var(--pw) * .021px);
  box-shadow: 0 0 0 calc(var(--pw) * .0028px) #5a5a5e inset, 0 calc(var(--pw) * .04px) calc(var(--pw) * .12px) rgba(0,0,0,.9), 0 0 calc(var(--pw) * .25px) rgba(34,139,74,.12); }
.phone .screen { position: relative; border-radius: calc(var(--pw) * .118px); overflow: hidden; background: #000; }
.phone .screen img { display: block; width: 100%; }
.phone .island { position: absolute; left: 50%; transform: translateX(-50%); top: calc(var(--pw) * .0105px * 2.6); width: calc(var(--pw) * .29px); height: calc(var(--pw) * .085px); border-radius: 999px; background: #000; }
.pad { position: absolute; border-radius: calc(var(--pw) * .055px); background: linear-gradient(145deg, #3a3a3c, #121214 45%, #2a2a2c); padding: calc(var(--pw) * .024px);
  box-shadow: 0 0 0 calc(var(--pw) * .002px) #5a5a5e inset, 0 calc(var(--pw) * .03px) calc(var(--pw) * .1px) rgba(0,0,0,.9); }
.pad .screen { border-radius: calc(var(--pw) * .033px); overflow: hidden; background: #000; }
.pad .screen img { display: block; width: 100%; }
.win { position: absolute; border-radius: calc(var(--pw) * .012px); overflow: hidden; box-shadow: 0 0 0 1px rgba(255,255,255,.18), 0 calc(var(--pw) * .02px) calc(var(--pw) * .07px) rgba(0,0,0,.95); background: #000; }
.win img { display: block; width: 100%; }
`;

const LOGO = `<svg viewBox="0 0 64 54"><path d="M32 1 63 53H1Z" fill="#fff"/><path d="M32 22v31" stroke="#000" stroke-width="6"/></svg>`;

function words(s, kind) {
  return s.sub[kind] ?? s.sub.all;
}

function head(s, size, layout) {
  const k = size.kind;
  const top = s.chips
    ? `<div class="chips label">${s.chips.map(([a, b, c]) => `<span class="chip">${a} <b class="${c || ""}">${b}</b></span>`).join("")}</div>`
    : `<div class="kicker label">${s.kicker}</div>`;
  return `${top}
    <h1 style="font-size:${layout.h1}px;margin-top:${layout.gap}px">${s.title.map((t) => `<span>${t}</span>`).join("")}</h1>
    <p class="sub" style="font-size:${layout.sub}px;margin-top:${layout.gap * 0.8}px;max-width:${layout.subw}px">${words(s, k)}</p>`;
}

// The capture for a slide, with a status bar or title bar when it was made
// without one (the assistant comes from a computer copy, see README.md).
function screenImgs(s, size) {
  const c = size.cap;
  if (s.shot !== "assist") return `<img src="${cap(`${c}-${s.shot}.png`)}">`;
  if (size.kind === "phone")
    return `<div style="aspect-ratio:1320/177;overflow:hidden"><img src="${cap("ip-home.png")}"></div><img src="${cap("assist-ip.png")}">`;
  if (size.kind === "pad")
    return `<div style="aspect-ratio:2064/48;overflow:hidden"><img src="${cap("pad-home.png")}"></div><img src="${cap("assist-pad.png")}">`;
  return `<div style="overflow:hidden;aspect-ratio:2480/56"><img src="${cap("mac-home.png")}"></div><img src="${cap("assist-mac.png")}">`;
}

function page(s, size) {
  const { w, h, kind } = size;
  const S = w / 1320; // phone units
  let body = "";
  if (kind === "phone") {
    const pw = Math.round(w * 0.8);
    const L = { h1: Math.round(126 * S), sub: Math.round(44 * S), gap: Math.round(44 * S), subw: Math.round(1100 * S) };
    const deviceTop = s.facts ? null : Math.round(h * (s.chips ? 0.405 : 0.36));
    body = `
      <div class="globe" style="--gs:${w * 2.1};--gy:${h * (s.facts ? 0.66 : 0.47)};--dot:${2.2 * S};--gap:${15 * S}"></div>
      <div class="rim" style="--gs:${w * 2.1};--gy:${h * (s.facts ? 0.66 : 0.47)};--line:${2 * S}"></div>
      <div class="orbit" style="--gs:${w * 1.7};--gy:${h * (s.facts ? 0.69 : 0.5)};--line:${2 * S};transform:translateX(-50%) rotate(-14deg)"></div>
      <div class="headbox" style="position:absolute;left:${96 * S}px;right:${96 * S}px;top:${150 * S}px">${head(s, size, L)}</div>
      ${deviceTop !== null
        ? `<div class="phone device" style="--pw:${pw};width:${pw}px;left:${(w - pw) / 2}px;top:${deviceTop}px"><div class="screen">${screenImgs(s, size)}<div class="island"></div></div></div>`
        : closing(s, size, S)}`;
  } else if (kind === "pad") {
    const P = w / 2064;
    const pw = Math.round(w * 0.82);
    const L = { h1: Math.round(150 * P), sub: Math.round(50 * P), gap: Math.round(46 * P), subw: Math.round(1500 * P) };
    body = `
      <div class="globe" style="--gs:${w * 1.9};--gy:${h * (s.facts ? 0.68 : 0.5)};--dot:${2.6 * P};--gap:${18 * P}"></div>
      <div class="rim" style="--gs:${w * 1.9};--gy:${h * (s.facts ? 0.68 : 0.5)};--line:${2.4 * P}"></div>
      <div class="orbit" style="--gs:${w * 1.5};--gy:${h * (s.facts ? 0.71 : 0.53)};--line:${2.4 * P};transform:translateX(-50%) rotate(-12deg)"></div>
      <div class="headbox" style="position:absolute;left:${150 * P}px;right:${150 * P}px;top:${170 * P}px;--s:${P * 1.25}">${head(s, size, L)}</div>
      ${s.facts ? closing(s, size, P * 1.25) : `<div class="pad device" style="--pw:${pw};width:${pw}px;left:${(w - pw) / 2}px;top:${Math.round(h * (s.chips ? 0.43 : 0.37))}px"><div class="screen">${screenImgs(s, size)}</div></div>`}`;
  } else {
    const M = w / 2880;
    const pw = Math.round(w * 0.58);
    const L = { h1: Math.round(118 * M), sub: Math.round(40 * M), gap: Math.round(40 * M), subw: Math.round(860 * M) };
    body = `
      <div class="globe" style="--gs:${w * 1.15};--gy:${h * 0.42};--dot:${2.4 * M};--gap:${17 * M}"></div>
      <div class="rim" style="--gs:${w * 1.15};--gy:${h * 0.42};--line:${2.2 * M}"></div>
      <div class="orbit" style="--gs:${w * 0.95};--gy:${h * 0.5};--line:${2.2 * M};transform:translateX(-50%) rotate(-10deg)"></div>
      <div style="position:absolute;left:${150 * M}px;width:${860 * M}px;top:${s.facts ? 300 * M : 360 * M}px;--s:${M * 1.05}">${head(s, size, L)}${s.facts ? closing(s, size, M * 1.05, true) : ""}</div>
      ${s.facts ? "" : `<div class="win" style="--pw:${pw};width:${pw}px;left:${w - pw - 110 * M}px;top:${(h - pw * (1720 / 2480)) / 2}px">${screenImgs(s, size)}</div>`}`;
  }
  return `<!doctype html><html><head><meta charset="utf-8"><style>${CSS}</style></head>
    <body style="--w:${w}px;--h:${h}px;--s:${w / 1320}">${body}</body></html>`;
}

// The last picture has no screen: the numbers, and the mark.
function closing(s, size, sc, inline = false) {
  const facts = `<div class="facts" style="--s:${sc};margin-top:${80 * sc}px">${s.facts.map(([n, l]) => `<div><strong>${n}</strong><span>${l}</span></div>`).join("")}</div>
    <div class="mark" style="font-size:${64 * sc}px;margin-top:${110 * sc}px">${LOGO}<span>OUTPOST</span></div>
    <p class="label" style="font-size:${26 * sc}px;color:#8a8a8a;margin-top:${28 * sc}px">projectoutpost.org // free software</p>`;
  if (inline) return facts;
  const left = size.kind === "pad" ? 150 * (size.w / 2064) : 96 * (size.w / 1320);
  return `<div class="device" style="position:absolute;left:${left}px;right:${left}px;top:0">${facts}</div>`;
}

// The product page header (21:9, 3840 × 1646): the words inside Apple's
// safe area (1646 × 661 at 1097, 493), the devices around it.
function header() {
  const w = 3840, h = 1646;
  const pw = 760;
  const ww = 1500;
  return `<!doctype html><html><head><meta charset="utf-8"><style>${CSS}</style></head>
  <body style="--w:${w}px;--h:${h}px;--s:2.2">
    <div class="globe" style="--gs:${w * 1.05};--gy:${h * 0.3};--dot:3.6;--gap:26"></div>
    <div class="rim" style="--gs:${w * 1.05};--gy:${h * 0.3};--line:3"></div>
    <div class="orbit" style="--gs:${w * 0.85};--gy:${h * 0.38};--line:3;transform:translateX(-50%) rotate(-8deg)"></div>
    <div class="phone" style="--pw:${pw};width:${pw}px;left:220px;top:300px;transform:rotate(-6deg)"><div class="screen"><img src="${cap("ip-maps.png")}"><div class="island"></div></div></div>
    <div class="win" style="--pw:${ww};width:${ww}px;left:${w - ww + 260}px;top:430px;transform:rotate(4deg)"><img src="${cap("mac-library.png")}"></div>
    <div style="position:absolute;left:1097px;top:493px;width:1646px;height:661px;display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center">
      <div class="chips label" style="--s:2;justify-content:center"><span class="chip">Internet <b class="red">Down</b></span><span class="chip">Library <b>Open</b></span></div>
      <h1 style="font-size:150px;margin-top:46px"><span>Information</span><span>is power.</span></h1>
      <div class="mark" style="font-size:54px;margin-top:46px;--s:2">${LOGO}<span>OUTPOST</span></div>
    </div>
  </body></html>`;
}

// --- drawing -----------------------------------------------------------------
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const chrome = spawn("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  ["--headless=new", "--remote-debugging-port=19231", "--allow-file-access-from-files", "--user-data-dir=" + path.join(outDir, ".chrome"), "about:blank"], { stdio: "ignore" });
let ws;
for (let i = 0; i < 60 && !ws; i++) {
  await sleep(250);
  try {
    const t = await (await fetch("http://127.0.0.1:19231/json")).json();
    const p = t.find((x) => x.type === "page");
    if (p) ws = new WebSocket(p.webSocketDebuggerUrl);
  } catch {}
}
await new Promise((r) => ws.addEventListener("open", r));
let id = 0;
const pend = new Map();
ws.addEventListener("message", (e) => { const m = JSON.parse(e.data); if (m.id && pend.has(m.id)) { pend.get(m.id)(m); pend.delete(m.id); } });
const send = (method, params = {}) => new Promise((r) => { const i = ++id; pend.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });

async function draw(html, w, h, file) {
  const tmp = path.join(outDir, ".page.html");
  writeFileSync(tmp, html);
  await send("Emulation.setDeviceMetricsOverride", { width: w, height: h, deviceScaleFactor: 1, mobile: false });
  await send("Page.navigate", { url: "file://" + tmp });
  await sleep(600);
  await send("Runtime.evaluate", { expression: "Promise.all([document.fonts.ready, ...[...document.images].map(i=>i.decode().catch(()=>{}))])", awaitPromise: true });
  await send("Runtime.evaluate", { expression: `for (const h of document.querySelectorAll('h1')) { let f = parseFloat(getComputedStyle(h).fontSize); const max = h.parentElement.clientWidth; while (f > 20 && [...h.children].some((c) => c.getBoundingClientRect().width > max)) { f -= 2; h.style.fontSize = f + 'px'; } }` });
  await send("Runtime.evaluate", { expression: `(() => { const hd = document.querySelector('.headbox'), d = document.querySelector('.device'); if (hd && d) d.style.top = (hd.getBoundingClientRect().bottom + innerHeight * (d.classList.contains('phone') || d.classList.contains('pad') ? 0.04 : 0.07)) + 'px'; })()` });
  await sleep(300);
  const s = await send("Page.captureScreenshot", { format: "png", clip: { x: 0, y: 0, width: w, height: h, scale: 1 } });
  writeFileSync(file, Buffer.from(s.result.data, "base64"));
  console.log(path.relative(outDir, file));
}

for (const [name, size] of Object.entries(SIZES)) {
  mkdirSync(path.join(outDir, name), { recursive: true });
  for (const s of SLIDES) await draw(page(s, size), size.w, size.h, path.join(outDir, name, `${s.id}.png`));
}
mkdirSync(path.join(outDir, "header"), { recursive: true });
await draw(header(), 3840, 1646, path.join(outDir, "header", "header-3840x1646.png"));
ws.close();
chrome.kill();
