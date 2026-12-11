// Takes a request to join the app's beta: a first and last name and an email,
// kept in the site's database until the beta ends (see /privacy).
import { neon } from "@neondatabase/serverless";
import { checkBetaRequest } from "@/lib/beta";

export const dynamic = "force-dynamic";

const MAX_BODY = 2048;
// A few requests per address in ten minutes, per running instance: enough
// for a person who mistyped, not for someone filling the list.
const WINDOW_MS = 10 * 60 * 1000;
const PER_WINDOW = 5;
// A flood guard for the database, however many instances run: far above
// any real rate of people asking, so it only ever stops a flood.
const PER_HOUR_ALL = 2000;
const MAX_TRACKED = 10_000;
const seen = new Map<string, number[]>();
let lastSweep = 0;

// One person on IPv6 may hold a whole /64; count it as one address.
function key(ip: string): string {
  return ip.includes(":") ? ip.split(":").slice(0, 4).join(":") : ip;
}

function limited(ip: string): boolean {
  const now = Date.now();
  const k = key(ip);
  const recent = (seen.get(k) ?? []).filter((t) => now - t < WINDOW_MS);
  recent.push(now);
  seen.delete(k); // re-inserted last, so the map's order is oldest first
  seen.set(k, recent);
  if (seen.size > MAX_TRACKED && now - lastSweep > 60_000) {
    lastSweep = now;
    for (const [a, ts] of seen) if (now - ts[ts.length - 1] >= WINDOW_MS) seen.delete(a);
  }
  // Never more than the cap: the longest-quiet addresses go first.
  for (const a of seen.keys()) {
    if (seen.size <= MAX_TRACKED) break;
    seen.delete(a);
  }
  return recent.length > PER_WINDOW;
}

let ready: Promise<unknown> | null = null;

function db() {
  const url = process.env.DATABASE_URL;
  if (!url) throw new Error("DATABASE_URL is not set");
  const sql = neon(url);
  ready ??= sql`CREATE TABLE IF NOT EXISTS beta_requests (
    id bigserial PRIMARY KEY,
    first_name text NOT NULL,
    last_name text NOT NULL,
    email text NOT NULL UNIQUE,
    created_at timestamptz NOT NULL DEFAULT now(),
    invited_at timestamptz
  )`.catch((e) => {
    ready = null;
    throw e;
  });
  return { sql, ready };
}

function reply(status: number, body: object) {
  return Response.json(body, { status, headers: { "Cache-Control": "no-store" } });
}

export async function POST(req: Request) {
  // Only the site's own form may post here.
  const origin = req.headers.get("origin");
  const host = req.headers.get("x-forwarded-host") ?? req.headers.get("host");
  if (!origin || !host || new URL(origin).host !== host) return reply(403, { error: "Please use the form on projectoutpost.org." });

  // Vercel sets x-real-ip itself; a client cannot choose it.
  const ip = req.headers.get("x-real-ip")?.trim() || "unknown";
  if (limited(ip)) return reply(429, { error: "Too many requests. Please try again in a few minutes." });

  const raw = await req.text();
  if (raw.length > MAX_BODY) return reply(413, { error: "That request is too large." });
  let body: unknown;
  try {
    body = JSON.parse(raw);
  } catch {
    return reply(400, { error: "That request could not be read." });
  }

  const checked = checkBetaRequest(body);
  if (!checked.ok) return reply(400, { error: checked.error });
  if ("spam" in checked) return reply(200, { ok: true });

  const { firstName, lastName, email } = checked.request;
  try {
    const { sql, ready } = db();
    await ready;
    const [{ n }] = await sql`SELECT count(*)::int AS n FROM beta_requests WHERE created_at > now() - interval '1 hour'`;
    if (n >= PER_HOUR_ALL) {
      console.warn(`beta requests: ${n} in the last hour; refusing more until it slows`);
      return reply(429, { error: "Lots of people are asking right now. Please try again in an hour." });
    }
    // Asking twice is fine: the first request stands, and the answer is the
    // same, so the form never tells anyone whose email is already listed.
    await sql`INSERT INTO beta_requests (first_name, last_name, email)
              VALUES (${firstName}, ${lastName}, ${email})
              ON CONFLICT (email) DO NOTHING`;
  } catch (e) {
    console.error("beta request not saved:", e instanceof Error ? e.message : e);
    return reply(503, { error: "That did not go through. Please try again in a minute." });
  }
  return reply(200, { ok: true });
}
