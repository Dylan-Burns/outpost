// End-to-end on iPhones and iPads: a fresh node is claimed and set up on a
// phone, then every page is opened on phones and tablets, upright and on
// their side, in WebKit (the engine every iOS browser uses). On each page it
// checks what goes wrong on these devices in particular: content wider than
// the screen, form fields that make Safari zoom in, buttons too small for a
// finger, and the pieces that make "Add to Home Screen" work.
// WebKit on a desktop is not Safari on a real iPhone: see the notes at the
// end of this file for what this cannot show.
// Usage: node ios.e2e.mjs <outpost-binary> <bin-dir> <work-dir> <screenshot-dir> [<data-dir-to-start-from>]
// The last argument is for running the pages again without downloading: the
// data folder of a node this test has already set up (kept from <work-dir>).
import { webkit, devices } from "playwright";
import { spawn } from "node:child_process";
import { createServer } from "node:http";
import { cpSync, mkdirSync, readFileSync, rmSync } from "node:fs";

const [bin, toolDir, work, shots, seed] = process.argv.slice(2);
const port = 18620;
const base = `http://127.0.0.1:${port}`;
const password = "correct horse battery";
mkdirSync(shots, { recursive: true });
let node;
// Starts a node on an empty data folder, or on a copy of the one given.
const start = async (from) => {
  if (node) {
    node.kill();
    await new Promise((r) => setTimeout(r, 1000));
  }
  rmSync(work, { recursive: true, force: true });
  mkdirSync(work, { recursive: true });
  if (from) cpSync(from, work, { recursive: true });
  node = spawn(bin, ["serve", "-data", work, "-bin", toolDir, "-listen", `127.0.0.1:${port}`, "-library-listen", `127.0.0.1:${port + 1}`, "-kiwix-port", String(port + 2), "-ollama", `http://127.0.0.1:${port + 3}`], { stdio: "ignore" });
  await new Promise((r) => setTimeout(r, 1500));
};

// A stand-in for Ollama, the program behind the assistant, so that an answer
// can be watched arriving on a phone without a model on this machine. It
// "downloads" any model at once and answers every question with the same
// words, one every tenth of a second.
const words = "The sky is blue because air scatters blue light from the sun more than it scatters red light.".split(" ");
const ollama = createServer(async (req, res) => {
  const line = (o) => res.write(JSON.stringify(o) + "\n");
  if (req.url === "/api/version") return res.end('{"version":"0.12.0"}');
  if (req.url === "/api/tags") return res.end('{"models":[]}');
  if (req.url === "/api/pull") return res.end('{"status":"success"}\n');
  if (req.url === "/api/chat") {
    res.writeHead(200, { "Content-Type": "application/x-ndjson" });
    for (const w of words) {
      if (res.destroyed) return;
      line({ message: { role: "assistant", content: w + " " } });
      await new Promise((r) => setTimeout(r, 100));
    }
    line({ message: { role: "assistant", content: "" }, done: true });
    return res.end();
  }
  res.end("{}");
}).listen(port + 3, "127.0.0.1");

const problems = [];
const fail = (m) => { console.error("FAIL:", m); node.kill(); ollama.close(); process.exit(1); };
await start();

const side = (d) => ({ ...d, viewport: { width: d.viewport.height, height: d.viewport.width } });
const profiles = [
  ["iphone-se", { ...devices["iPhone SE"], viewport: { width: 320, height: 568 } }], // the narrowest screen iOS 15 runs on
  ["iphone-13", devices["iPhone 13"]],
  ["iphone-13-side", devices["iPhone 13 landscape"]],
  ["iphone-15-pro-max", devices["iPhone 15 Pro Max"]],
  ["ipad", devices["iPad (gen 7)"]],
  ["ipad-side", devices["iPad (gen 7) landscape"]],
  ["ipad-pro-11", devices["iPad Pro 11"]],
  ["ipad-pro-11-side", side(devices["iPad Pro 11"])],
];

// What is wrong with the page as it stands, for a finger and a small screen.
async function audit(page, where) {
  const found = await page.evaluate(() => {
    const out = [];
    const seen = (el) => {
      const r = el.getBoundingClientRect();
      const s = getComputedStyle(el);
      return r.width > 0 && r.height > 0 && s.visibility !== "hidden" && s.display !== "none";
    };
    const name = (el) => `${el.tagName.toLowerCase()}${el.className && typeof el.className === "string" ? "." + el.className.trim().split(/\s+/).join(".") : ""} "${(el.getAttribute("aria-label") || el.textContent || el.getAttribute("placeholder") || "").trim().slice(0, 30)}"`;
    const doc = document.documentElement;
    if (doc.scrollWidth > window.innerWidth + 1) {
      // Name what sticks out, so the report says where to look.
      const wide = [...document.querySelectorAll("body *")].filter((el) => seen(el) && el.getBoundingClientRect().right > window.innerWidth + 1 && !el.closest(".nav, .steps, .regions, #map"));
      out.push(`the page is ${doc.scrollWidth}px wide on a ${window.innerWidth}px screen (${wide.slice(0, 3).map(name).join(", ")})`);
    }
    // Words that run out of their own box and over their neighbour.
    for (const el of document.querySelectorAll(".steps li, .nav a, .btn, .badge, .job-state, .chip")) {
      if (seen(el) && el.scrollWidth > el.clientWidth + 1) out.push(`${name(el)} is wider than its box and runs over what is next to it`);
    }
    // Safari zooms the page when a field with text under 16px takes focus.
    for (const el of document.querySelectorAll("input:not([type=checkbox]):not([type=radio]), select, textarea")) {
      if (seen(el) && parseFloat(getComputedStyle(el).fontSize) < 16) out.push(`${name(el)} has ${getComputedStyle(el).fontSize} text: Safari zooms in when it is tapped`);
    }
    // Things to tap: 44px is Apple's figure; a row that is wide but a little
    // short is still easy to hit, so only the truly small are named.
    for (const el of document.querySelectorAll("a[href], button, input, select, textarea, summary, label.choice, label.switch, .regions label")) {
      if (!seen(el) || el.closest("#map") || el.classList.contains("skip")) continue;
      if (el.matches("input[type=checkbox], input[type=radio]") && el.closest("label")) continue; // the label is the target
      if (el.matches("p a, li a, td a, .hint a, .small a, span a") && !el.classList.contains("btn")) continue; // a link in running text
      const r = el.getBoundingClientRect();
      if (r.height < 40 || r.width < 40) out.push(`${name(el)} is ${Math.round(r.width)}x${Math.round(r.height)}px: small for a finger`);
    }
    return out;
  });
  for (const f of new Set(found)) problems.push(`${where}: ${f}`);
}

async function shot(page, profile, name) {
  await page.waitForTimeout(250);
  await page.screenshot({ path: `${shots}/${profile}-${name}.png` });
}

const browser = await webkit.launch();
const errors = [];
const open = async (profile) => {
  const context = await browser.newContext({ ...profile, baseURL: base });
  // An Outpost is reached over plain http, where browsers withhold the modern
  // clipboard; on this machine's own address they would offer it. Take it
  // away, and note what gets copied the older way.
  await context.addInitScript(() => {
    Object.defineProperty(navigator, "clipboard", { value: undefined, configurable: true });
    window.copied = [];
    document.addEventListener("copy", () => window.copied.push(String(window.getSelection())));
  });
  const page = await context.newPage();
  page.on("pageerror", (e) => errors.push(String(e)));
  page.on("console", (m) => m.type() === "error" && !/Failed to load resource/.test(m.text()) && errors.push(m.text()));
  return { context, page };
};

try {
  // ---- Setting up a new node from a phone.
  {
    const P = "iphone-13";
    const { context, page } = await open(devices["iPhone 13"]);
    const code = readFileSync(`${work}/setup-code`, "utf8").trim();
    await page.goto("/");
    await page.getByRole("heading", { name: "Welcome to Outpost" }).waitFor();
    await audit(page, `${P} claim`);
    await shot(page, P, "1-claim");
    await page.getByLabel("Setup code").fill(code);
    await page.getByLabel("Choose a password").fill(password);
    await page.getByLabel("Repeat the password").fill(password);
    await page.getByRole("button", { name: "Start setup" }).tap();
    await page.getByRole("heading", { name: "What should your Outpost do?" }).waitFor();
    await page.getByLabel("Give it a name").fill("Cabin");
    await audit(page, `${P} wizard: apps`);
    await shot(page, P, "2-apps");
    await page.getByRole("button", { name: "Continue" }).tap();
    await page.getByRole("heading", { name: "How much Wikipedia?" }).waitFor();
    await audit(page, `${P} wizard: wikipedia`);
    await shot(page, P, "3-wikipedia");
    await page.getByRole("radio", { name: "None" }).check();
    await page.getByRole("button", { name: "Continue" }).tap();
    await page.getByRole("heading", { name: "Choose your subjects" }).waitFor();
    await audit(page, `${P} wizard: subjects`);
    await shot(page, P, "4-subjects");
    for (const cat of ["Medicine & first aid", "Survival & preparedness", "Repair & DIY"]) {
      await page.getByRole("group", { name: `${cat}: size` }).getByRole("button", { name: /^None/ }).tap();
    }
    await page.getByRole("button", { name: "Continue" }).tap();
    await page.getByRole("heading", { name: "Which maps?" }).waitFor();
    await page.getByLabel("Search map regions").fill("Macau");
    await page.getByRole("checkbox", { name: /Macau/ }).check();
    await audit(page, `${P} wizard: maps`);
    await shot(page, P, "5-maps");
    await page.getByRole("button", { name: "Continue" }).tap();
    await page.getByRole("heading", { name: "AI models" }).waitFor();
    await audit(page, `${P} wizard: models`);
    await shot(page, P, "5b-models");
    await page.getByRole("button", { name: "Continue" }).tap();
    await page.getByRole("heading", { name: "Ready to download" }).waitFor();
    await audit(page, `${P} wizard: review`);
    await shot(page, P, "6-review");
    if (!seed) {
      await page.getByRole("button", { name: "Start downloading" }).tap();
      await page.getByRole("heading", { name: "Downloads" }).waitFor();
      await page.locator(".jobs .job").nth(3).waitFor();
      await audit(page, `${P} downloads, running`);
      await shot(page, P, "7-downloading");
      await page.getByRole("heading", { name: "Everything is ready" }).waitFor({ timeout: 300000 }).catch(async () => { await page.screenshot({ path: `${shots}/error.png`, fullPage: true }); fail("downloads did not finish (is the map build the catalog names still published?)"); });
    }
    await context.close();
    if (seed) await start(seed);
  }

  // ---- Every page, on every device.
  for (const [P, profile] of profiles) {
    const { context, page } = await open(profile);
    const see = async (name) => { await audit(page, `${P} ${name}`); await shot(page, P, name); };

    // A visitor first: nobody has signed in.
    await page.goto("/");
    await page.getByRole("heading", { name: "Cabin" }).waitFor();
    await see("home-visitor");

    // The pieces "Add to Home Screen" reads.
    const head = await page.evaluate(() => ({
      viewport: document.querySelector('meta[name="viewport"]')?.content || "",
      icon: document.querySelector('link[rel="apple-touch-icon"]')?.getAttribute("href") || "",
      manifest: document.querySelector('link[rel="manifest"]')?.getAttribute("href") || "",
      title: document.querySelector('meta[name="apple-mobile-web-app-title"]')?.content || "",
    }));
    if (!/viewport-fit=cover/.test(head.viewport)) problems.push(`${P}: the page does not ask for the whole screen (viewport-fit=cover)`);
    if (/user-scalable=no|maximum-scale/.test(head.viewport)) problems.push(`${P}: the page stops people from zooming`);
    if (!head.icon || !head.manifest || !head.title) problems.push(`${P}: missing Home Screen icon, manifest or title`);
    if (P === profiles[0][0] && head.icon && head.manifest) {
      const icon = await context.request.get(head.icon);
      const bytes = await icon.body();
      // A PNG says how big it is in bytes 16 to 23.
      if (!icon.ok() || icon.headers()["content-type"] !== "image/png" || bytes.readUInt32BE(16) !== 180 || bytes.readUInt32BE(20) !== 180) problems.push("the Home Screen icon is not a 180px PNG");
      const man = await context.request.get(head.manifest);
      const m = man.ok() ? await man.json().catch(() => null) : null;
      if (!m || m.display !== "standalone" || m.start_url !== "/" || !(m.icons || []).length) problems.push("the web app manifest is missing or incomplete");
      else for (const i of m.icons) if (!(await context.request.get(i.src)).ok()) problems.push(`the manifest names an icon that is not there: ${i.src}`);
    }

    await page.getByRole("link", { name: "Maps", exact: true }).tap();
    await page.locator("#map canvas").waitFor({ timeout: 20000 });
    await page.waitForTimeout(2500);
    await see("map");
    // The map and its list must both fit: neither may push the other off.
    const map = await page.evaluate(() => {
      const m = document.querySelector("#map").getBoundingClientRect();
      const c = document.querySelector("#map canvas");
      return { top: m.top + scrollY, height: m.height, width: m.width, canvas: c.width > 0 && c.height > 0, screen: innerHeight, page: document.documentElement.scrollHeight };
    });
    if (!map.canvas) problems.push(`${P} map: nothing was drawn`);
    if (map.height < 240) problems.push(`${P} map: the map is only ${Math.round(map.height)}px tall`);
    if (map.height > map.screen) problems.push(`${P} map: the map is taller than the screen (${Math.round(map.height)} of ${map.screen}px), so it cannot be seen whole`);
    // A finger on the map moves the map; the page must still be scrollable
    // from beside it, which needs somewhere beside it to put a finger.
    if (map.page > map.screen + 1 && map.width > profile.viewport.width - 24 && map.height > map.screen - 80) problems.push(`${P} map: the map fills the screen edge to edge, leaving nowhere to scroll the page from`);

    await page.getByRole("link", { name: "Library", exact: true }).tap();
    await page.getByRole("heading", { name: "Library" }).waitFor();
    await see("library");
    await page.getByRole("link", { name: "Search", exact: true }).tap();
    await page.getByRole("heading", { name: "Search" }).waitFor();
    await see("search");

    // Signing in, and staying signed in when the page is opened again.
    await page.getByRole("banner").getByRole("link", { name: "Sign in" }).tap();
    await page.getByRole("heading", { name: "Sign in" }).waitFor();
    await see("sign-in");
    await page.getByLabel("Password").fill(password);
    await page.getByRole("button", { name: "Sign in" }).tap();
    await page.getByRole("banner").getByRole("button", { name: "Sign out" }).waitFor();
    await page.reload();
    await page.getByRole("banner").getByRole("button", { name: "Sign out" }).waitFor({ timeout: 5000 }).catch(() => problems.push(`${P}: signing in did not last past a reload`));
    await see("home");

    await page.goto("/content");
    await page.getByRole("heading", { name: "Content" }).waitFor();
    await page.waitForTimeout(600);
    await see("content");
    await page.screenshot({ path: `${shots}/${P}-content-full.png`, fullPage: true });
    await page.goto("/downloads");
    await page.getByRole("heading", { name: "Downloads" }).waitFor();
    await page.locator(".jobs .job").first().waitFor();
    await see("downloads");
    await page.goto("/settings");
    await page.getByRole("heading", { name: "Settings" }).waitFor();
    await page.waitForTimeout(600);
    await see("settings");
    await page.screenshot({ path: `${shots}/${P}-settings-full.png`, fullPage: true });

    // Copying a command works over plain http, where the modern clipboard is
    // withheld: the button must say it worked.
    const copy = page.getByRole("button", { name: "Copy", exact: true }).first();
    if (await copy.count()) {
      await copy.scrollIntoViewIfNeeded();
      const line = (await page.locator(".copyline code").first().textContent()).trim();
      await copy.tap();
      await page.getByRole("button", { name: "Copied" }).first().waitFor({ timeout: 2000 }).catch(() => problems.push(`${P} settings: the Copy button did not copy`));
      const got = await page.evaluate(() => ({ copied: window.copied, field: !!document.activeElement && /^(TEXTAREA|INPUT)$/.test(document.activeElement.tagName) }));
      if (got.copied.length !== 1 || got.copied[0] !== line) problems.push(`${P} settings: Copy put ${JSON.stringify(got.copied)} on the clipboard, not the line shown`);
      // A field taking focus would bring up the keyboard and move the page.
      if (got.field) problems.push(`${P} settings: copying left the keyboard's focus in a hidden field`);
    } else problems.push(`${P} settings: no Copy button was found`);

    // An answer from the assistant arrives a word at a time. It must show as
    // it arrives (Safari reading the reply as a stream), and Stop must stop it.
    await page.goto("/assistant");
    await page.getByLabel("Question").waitFor();
    await see("assistant");
    await page.getByLabel("Question").fill("Why is the sky blue?");
    await page.getByRole("button", { name: "Ask" }).tap();
    const lengths = new Set();
    for (let i = 0; i < 150 && !(await page.getByRole("button", { name: "Ask" }).count()); i++) {
      const a = await page.locator(".msg.a").last().textContent().catch(() => "");
      if (a.includes("The sky")) lengths.add(a.length);
      await page.waitForTimeout(100);
    }
    const answer = await page.locator(".msg.a").last().textContent();
    if (!answer.includes(words.join(" "))) problems.push(`${P} assistant: the answer did not arrive whole: ${JSON.stringify(answer.slice(0, 120))}`);
    if (lengths.size < 4) problems.push(`${P} assistant: the answer appeared all at once, not as it was written (${lengths.size} steps seen)`);
    await see("assistant-answered");
    await page.getByLabel("Question").fill("And why is the sunset red?");
    await page.getByRole("button", { name: "Ask" }).tap();
    await page.getByRole("button", { name: "Stop" }).tap();
    await page.getByRole("button", { name: "Ask" }).waitFor({ timeout: 3000 }).catch(() => problems.push(`${P} assistant: Stop did not stop the answer`));

    // With no browser bar (opened from the Home Screen) the top bar is the
    // only way around: it must be on screen on every page and lead home.
    for (const path of ["/maps", "/settings", "/assistant", "/nowhere"]) {
      await page.goto(path);
      await page.getByRole("banner").getByRole("link", { name: "Cabin" }).waitFor({ timeout: 5000 }).catch(() => problems.push(`${P} ${path}: no way back to the first page`));
    }
    await page.getByRole("banner").getByRole("button", { name: "Sign out" }).tap();
    await page.getByRole("banner").getByRole("link", { name: "Sign in" }).waitFor();
    await context.close();
  }

  if (errors.length) problems.push("browser errors: " + [...new Set(errors)].join(" | "));
  if (problems.length) {
    for (const p of problems) console.error(" -", p);
    fail(`${problems.length} problem(s) on iPhone and iPad screens`);
  }
  console.log(`PASS: set up on a phone; ${profiles.length} iPhone and iPad screens through every page`);
} catch (e) {
  fail(e.stack || e.message);
} finally {
  await browser.close();
  node.kill();
  ollama.close();
}

// What this cannot show, and a real iPhone or iPad must:
//  - Safari's own bars sliding in and out as the page scrolls, and the
//    keyboard covering the lower half of the screen.
//  - The notch and the home indicator: desktop WebKit reports every
//    safe-area inset as 0.
//  - "Add to Home Screen" itself, and the page running without a browser bar.
//  - Pinching and dragging the map with two fingers.
//  - Whether the copy button really fills the iOS clipboard.
