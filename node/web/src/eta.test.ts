// Run: node --test src/eta.test.ts (Node 22.18 or later reads TypeScript).
import { test } from "node:test";
import assert from "node:assert/strict";
import { Estimate, rounded } from "./eta.ts";

const MB = 1e6;

/** Feeds one download into an estimate once a second; speed(t) says how fast it comes in. */
function run(total: number, seconds: number, speed: (t: number) => number, e = new Estimate()) {
  const shown: (number | undefined)[] = [];
  let done = 0;
  for (let t = 0; t <= seconds; t++) {
    if (t > 0) done = Math.min(total, done + speed(t));
    shown.push(e.track(t * 1000, [{ id: "a", done, moving: true }], total - done));
  }
  return shown;
}

test("says nothing until it has watched for a while", () => {
  const shown = run(1000 * MB, 15, () => 2 * MB);
  assert.ok(shown.every((s) => s === undefined));
});

test("a steady download counts down steadily and lands near the truth", () => {
  const shown = run(3600 * MB, 600, () => MB);
  const at = shown[600]!;
  assert.ok(Math.abs(at - 3000) < 60, `about 3000 s left, said ${at}`);
  for (let i = 31; i <= 600; i++) assert.ok(shown[i]! <= shown[i - 1]!, `went up at ${i}`);
});

test("bursts, as from the phone's background downloads, never make it jump up", () => {
  // Nothing for nine seconds, then ten seconds' worth at once: 1 MB/s on average.
  const shown = run(7200 * MB, 900, (t) => (t % 10 === 0 ? 10 * MB : 0));
  const after = shown.slice(60).map((s) => s!);
  for (let i = 1; i < after.length; i++) assert.ok(after[i] <= after[i - 1], `went up at ${i + 60}`);
  const truth = 7200 - 900;
  assert.ok(Math.abs(after[after.length - 1] - truth) / truth < 0.15, `about ${truth} s left, said ${after[after.length - 1]}`);
});

test("a wild speed swing barely moves it", () => {
  // 0.2 MB/s and 6 MB/s by turns every 20 s: about 3.1 MB/s on average.
  const shown = run(20000 * MB, 600, (t) => (Math.floor(t / 20) % 2 ? 6 * MB : 0.2 * MB));
  const tail = shown.slice(200).map((s) => s!);
  assert.ok(Math.max(...tail) / Math.min(...tail) < 1.3, `from ${Math.min(...tail)} to ${Math.max(...tail)}`);
});

test("a slowdown that lasts is let in, but only after a minute", () => {
  const e = new Estimate();
  let done = 0;
  let t = 0;
  const step = (speed: number) => {
    t++;
    done += speed;
    return e.track(t * 1000, [{ id: "a", done, moving: true }], 10000 * MB - done)!;
  };
  for (let i = 0; i < 300; i++) step(4 * MB);
  const before = step(4 * MB);
  const slow: number[] = [];
  for (let i = 0; i < 600; i++) slow.push(step(MB));
  assert.ok(slow[45] <= before, "held for the first minute");
  const truth = (10000 * MB - done) / MB;
  assert.ok(slow[599] > before && Math.abs(slow[599] - truth) / truth < 0.2, `rose toward ${truth}, said ${slow[599]}`);
});

test("choosing more to download starts it again", () => {
  const e = new Estimate();
  let done = 0;
  for (let t = 0; t <= 120; t++) {
    done = t * MB;
    e.track(t * 1000, [{ id: "a", done, moving: true }], 1000 * MB - done);
  }
  const more = e.track(121 * 1000, [{ id: "a", done: 121 * MB, moving: true }, { id: "b", done: 0, moving: false }], 6000 * MB - 121 * MB)!;
  assert.ok(Math.abs(more - 5879) < 120, `about 5879 s, said ${more}`);
});

test("reading back a file already here does not count as speed", () => {
  const e = new Estimate();
  let shown: number | undefined;
  for (let t = 0; t <= 60; t++) shown = e.track(t * 1000, [{ id: "a", done: t * 100 * MB, moving: false }], 1000 * MB);
  assert.equal(shown, undefined);
});

test("hours are shown in round numbers", () => {
  assert.equal(rounded(40), 60);
  assert.equal(rounded(25 * 60 + 10), 26 * 60);
  assert.equal(rounded(2 * 3600 + 13 * 60), 2 * 3600 + 15 * 60);
  assert.equal(rounded(5 * 3600 + 7 * 60), 5 * 3600);
});
