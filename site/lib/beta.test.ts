// Run: npm test (Node 22.18 or later reads TypeScript).
import { test } from "node:test";
import assert from "node:assert/strict";
import { checkBetaRequest } from "./beta.ts";

test("a full request is accepted, tidied", () => {
  const r = checkBetaRequest({ firstName: "  Ada ", lastName: "Lovelace", email: " Ada@Example.ORG " });
  assert.deepEqual(r, { ok: true, request: { firstName: "Ada", lastName: "Lovelace", email: "ada@example.org" } });
});

test("names from anywhere are fine", () => {
  const r = checkBetaRequest({ firstName: "Zoë", lastName: "O'Brien-Núñez", email: "z@example.co.uk" });
  assert.equal(r.ok, true);
  assert.ok(!("spam" in r));
});

test("a missing name or a bad email is refused with a reason", () => {
  for (const body of [
    { firstName: "", lastName: "L", email: "a@b.co" },
    { firstName: "A", lastName: "  ", email: "a@b.co" },
    { firstName: "A", lastName: "L", email: "not an email" },
    { firstName: "A", lastName: "L", email: "a@localhost" },
    { firstName: "A", lastName: "L", email: "a b@c.co" },
    { firstName: "A".repeat(61), lastName: "L", email: "a@b.co" },
    { firstName: "<script>", lastName: "L", email: "a@b.co" },
    { firstName: "A\u0000", lastName: "L", email: "a@b.co" },
    { firstName: "A", lastName: "L", email: "a@" + "b".repeat(250) + ".co" },
    null,
    "a string",
    { firstName: 5, lastName: ["L"], email: {} },
  ]) {
    const r = checkBetaRequest(body);
    assert.equal(r.ok, false, JSON.stringify(body));
    assert.ok(!r.ok && r.error.length > 0);
  }
});

test("a bot filling the hidden field is let through but not kept", () => {
  assert.deepEqual(checkBetaRequest({ firstName: "A", lastName: "L", email: "a@b.co", website: "http://spam" }), { ok: true, spam: true });
});
