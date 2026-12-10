// Removes the archive that smoke.mjs installed, while the library is serving
// it, and checks that the node carries on and the library drops it. Windows
// will not delete a file that is open, so this is where a Windows node would
// go wrong: the caller then checks that the file itself has gone from disk.
//
//   node remove.mjs <dashboard-url>
const [base] = process.argv.slice(2);
if (!base) {
  console.error("usage: node remove.mjs <dashboard-url>");
  process.exit(2);
}
const ARCHIVE = process.env.SMOKE_ARCHIVE || "devdocs_en_python";
const REGION = process.env.SMOKE_REGION || "map-pcn";
const PASSWORD = "smoke test passphrase";

let cookie = "";
let csrf = "";
const fail = (msg) => {
  console.error("FAIL:", msg);
  process.exit(1);
};
async function api(method, path, body) {
  const headers = { Origin: base };
  if (cookie) headers.Cookie = cookie;
  if (body !== undefined) headers["Content-Type"] = "application/json";
  if (method !== "GET" && csrf) headers["X-CSRF-Token"] = csrf;
  const res = await fetch(base + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  const set = res.headers.getSetCookie?.() || [];
  if (set.length) cookie = set.map((c) => c.split(";")[0]).join("; ");
  let json = {};
  try {
    json = JSON.parse(await res.text());
  } catch {
    json = {};
  }
  return { status: res.status, json };
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

let r = await api("POST", "/api/login", { password: PASSWORD });
if (r.status !== 200) fail(`sign-in failed: ${r.status}`);
r = await api("GET", "/api/status");
csrf = r.json.csrf;
if (!csrf) fail("no session after signing in");

r = await api("GET", "/api/library");
if (!(r.json.books || []).some((b) => b.id === ARCHIVE)) fail(`${ARCHIVE} is not in the library to begin with`);

r = await api("POST", "/api/selection", {
  apps: { library: true, maps: true, assistant: false },
  selection: { wikipedia: "none", tiers: {}, regions: [REGION], models: [], extra: [] },
});
if (r.status !== 200) fail(`the new selection was refused: ${r.status} ${JSON.stringify(r.json)}`);

const deadline = Date.now() + 2 * 60 * 1000;
for (;;) {
  r = await api("GET", "/api/jobs");
  const jobs = r.json.jobs || [];
  const bad = jobs.filter((j) => j.state === "failed");
  if (bad.length) fail(`removal failed: ${bad.map((j) => `${j.itemId}: ${j.error}`).join("; ")}`);
  if (jobs.every((j) => j.state === "done" || j.state === "cancelled")) break;
  if (Date.now() > deadline) fail(`removal did not finish: ${jobs.map((j) => `${j.itemId}=${j.state}`).join(" ")}`);
  await sleep(1000);
}
let gone = false;
for (let i = 0; i < 30 && !gone; i++) {
  r = await api("GET", "/api/library");
  gone = r.status === 200 && !(r.json.books || []).some((b) => b.id === ARCHIVE);
  if (!gone) await sleep(1000);
}
if (!gone) fail(`${ARCHIVE} is still in the library after it was removed`);
r = await api("GET", "/api/maps");
if (!(r.json.regions || []).some((x) => x.id === REGION)) fail("removing the archive took the map with it");
console.log("PASS");
