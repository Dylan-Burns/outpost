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
