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

test("addresses are grouped by what one person holds", async () => {
  const { limitKey } = await import("./beta.ts");
  // One IPv6 /64, however it is written.
  const same = ["2001:db8:0:0:1:2:3:4", "2001:db8::5", "2001:DB8:0:0::1", "2001:0db8:0000:0000:ffff::"];
  for (const ip of same) assert.equal(limitKey(ip), "2001:db8:0:0", ip);
  assert.notEqual(limitKey("2001:db8:0:1::1"), limitKey("2001:db8::1"));
  // IPv4, plain or mapped into IPv6, is one address.
  assert.equal(limitKey("203.0.113.9"), "203.0.113.9");
  assert.equal(limitKey("::ffff:203.0.113.9"), "203.0.113.9");
  assert.equal(limitKey("::ffff:cb00:7109"), "203.0.113.9");
  // Anything that is not an address shares one key, so it cannot dodge the limit.
  for (const bad of ["", "unknown", "1:2:3", "::1::2", "g::1", "1.2.3", "2001:db8::%eth0", "1:2:3:4:5:6:7:8:9"]) assert.equal(limitKey(bad), "other", bad);
});
