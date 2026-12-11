// Requests to join the beta of the app for iPhone, iPad and Mac: what is
// accepted, checked the same way in the form and on the server.

export type BetaRequest = { firstName: string; lastName: string; email: string };

export type Checked =
  | { ok: true; request: BetaRequest }
  | { ok: true; spam: true }
  | { ok: false; error: string };

const MAX_NAME = 60;
const MAX_EMAIL = 254;
// One @, something on both sides, a dot in the domain, no spaces.
const EMAIL = /^[^\s@]+@[^\s@.]+(\.[^\s@.]+)+$/;
// Control characters and angle brackets have no place in a name.
const BAD_NAME = /[\u0000-\u001f\u007f<>]/;

function text(v: unknown): string {
  return typeof v === "string" ? v.trim() : "";
}

/**
 * Checks a request as it arrives. The hidden field `website` is filled in
 * only by bots; such a request is answered as if it worked, and not kept.
 */
export function checkBetaRequest(body: unknown): Checked {
  const b = (body && typeof body === "object" ? body : {}) as Record<string, unknown>;
  if (text(b.website)) return { ok: true, spam: true };
  const firstName = text(b.firstName);
  const lastName = text(b.lastName);
  const email = text(b.email).toLowerCase();
  if (!firstName || !lastName) return { ok: false, error: "Please give your first and last name." };
  if (firstName.length > MAX_NAME || lastName.length > MAX_NAME) return { ok: false, error: "That name is too long." };
  if (BAD_NAME.test(firstName) || BAD_NAME.test(lastName)) return { ok: false, error: "Please use letters in your name." };
  if (email.length > MAX_EMAIL || !EMAIL.test(email)) return { ok: false, error: "Please give an email address that works." };
  return { ok: true, request: { firstName, lastName, email } };
}

/**
 * The key a client is rate-limited by: an IPv4 address as it is, an IPv6
 * address by its first 64 bits (one person may hold a whole /64), however
 * the address is written. IPv4 mapped into IPv6 counts as IPv4. Anything
 * that is not an address shares one key, so it cannot dodge the limit.
 */
export function limitKey(ip: string): string {
  const s = ip.trim().toLowerCase();
  const v4 = (t: string) => {
    const p = t.split(".");
    if (p.length !== 4 || !p.every((x) => /^\d{1,3}$/.test(x) && Number(x) <= 255)) return null;
    return p.map(Number).join(".");
  };
  if (!s.includes(":")) return v4(s) ?? "other";
  // A dotted IPv4 tail (::ffff:1.2.3.4) becomes two hextets.
  let t = s;
  const dot = t.lastIndexOf(":");
  if (t.slice(dot + 1).includes(".")) {
    const a = v4(t.slice(dot + 1));
    if (!a) return "other";
    const [b0, b1, b2, b3] = a.split(".").map(Number);
    t = `${t.slice(0, dot + 1)}${((b0 << 8) | b1).toString(16)}:${((b2 << 8) | b3).toString(16)}`;
  }
  const halves = t.split("::");
  if (halves.length > 2) return "other";
  const part = (h: string) => (h === "" ? [] : h.split(":"));
  const head = part(halves[0]);
  const tail = halves.length === 2 ? part(halves[1]) : [];
  const missing = 8 - head.length - tail.length;
  if (halves.length === 2 ? missing < 1 : missing !== 0) return "other";
  const words = [...head, ...Array(halves.length === 2 ? missing : 0).fill("0"), ...tail];
  if (!words.every((w) => /^[0-9a-f]{1,4}$/.test(w))) return "other";
  const n = words.map((w) => parseInt(w, 16));
  // ::ffff:a.b.c.d is IPv4.
  if (n.slice(0, 5).every((x) => x === 0) && n[5] === 0xffff) return `${n[6] >> 8}.${n[6] & 255}.${n[7] >> 8}.${n[7] & 255}`;
  return n.slice(0, 4).map((x) => x.toString(16)).join(":");
}
