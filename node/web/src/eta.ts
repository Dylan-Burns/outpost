// How long the downloads have left, told calmly.
//
// The speed the server reports covers the last few seconds only, and on a
// phone the system hands downloads over in bursts, so "time left" worked out
// from it leapt about: 6 hours, then 20 minutes, then 3 hours. This works it
// out from what actually arrived over the last three minutes, counts down
// between looks, and moves toward a new figure gradually: down at once in
// spirit (over about a minute), up only when a slowdown has lasted a minute.

export type Row = { id: string; done: number; moving: boolean };

const WINDOW = 180_000; // ms of history the speed is averaged over
const FIRST = 20_000; // ms to watch before saying anything
const GLIDE = 60; // s over which the figure moves to a new estimate
const HOLD = 60_000; // ms a slowdown must last before the figure may go up

export class Estimate {
  private last = new Map<string, number>();
  private got = 0;
  private samples: { t: number; got: number }[] = [];
  private shown: number | undefined;
  private shownAt = 0;
  private highSince: number | undefined;
  private lastLeft: number | undefined;

  /** Bytes a second over the last few minutes, or 0 while it is still watching. */
  rate = 0;

  /**
   * Takes one look at the downloads: each row's bytes so far, and whether
   * they are coming over the network (a file being read back does not count).
   * Returns the seconds to show, or undefined when there is nothing honest to say.
   */
  track(now: number, rows: Row[], left: number): number | undefined {
    for (const r of rows) {
      const prev = this.last.get(r.id);
      if (prev !== undefined && r.moving && r.done > prev) this.got += r.done - prev;
      this.last.set(r.id, r.done);
    }
    this.samples.push({ t: now, got: this.got });
    while (this.samples.length > 2 && now - this.samples[1].t >= WINDOW) this.samples.shift();

    // More was chosen: the old countdown no longer means anything.
    if (this.lastLeft !== undefined && left > this.lastLeft * 1.01 + 1) this.shown = undefined;
    this.lastLeft = left;

    const first = this.samples[0];
    const span = (now - first.t) / 1000;
    const arrived = this.got - first.got;
    if (left <= 0 || span * 1000 < FIRST || arrived <= 0) {
      this.rate = 0;
      this.shown = undefined;
      return undefined;
    }
    this.rate = arrived / span;
    const fresh = left / this.rate;

    if (this.shown === undefined) {
      this.shown = fresh;
      this.highSince = undefined;
    } else {
      const dt = Math.max(0, (now - this.shownAt) / 1000);
      const countdown = Math.max(0, this.shown - dt);
      const pull = Math.min(1, dt / GLIDE);
      if (fresh < countdown) {
        // While little has been watched the first guess is rough, so let it fall faster.
        const down = Math.min(1, dt / (GLIDE * Math.min(1, (span * 1000) / WINDOW)));
        this.shown = countdown - (countdown - fresh) * down;
        this.highSince = undefined;
      } else if (fresh > countdown * 1.1 + 30) {
        this.highSince ??= now;
        this.shown = now - this.highSince >= HOLD ? countdown + (fresh - countdown) * pull : countdown;
      } else {
        this.shown = countdown;
        this.highSince = undefined;
      }
    }
    this.shownAt = now;
    return Math.max(this.shown, 30);
  }
}

/** Seconds rounded the way a person says them: whole minutes, then fives, then quarters of an hour. */
export function rounded(seconds: number): number {
  if (seconds < 3600) return Math.max(1, Math.ceil(seconds / 60)) * 60;
  if (seconds < 3 * 3600) return Math.round(seconds / 300) * 300;
  return Math.round(seconds / 900) * 900;
}

// One estimate per thing on screen, kept while pages come and go.
const all = new Map<string, Estimate>();
export function estimate(key: string): Estimate {
  let e = all.get(key);
  if (!e) all.set(key, (e = new Estimate()));
  return e;
}
