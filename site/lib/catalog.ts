import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";

export type Item = {
  id: string;
  kind: string;
  title: string;
  description?: string;
  publisher?: string;
  license?: string;
  size: number;
  date?: string;
  notice?: string;
  group?: string;
  model?: string;
  ramGB?: number;
};
export type Category = {
  id: string;
  name: string;
  description: string;
  kind: "tiered" | "single";
  tiers?: Record<string, string[]>;
  options?: { id: string; label: string; description?: string; items: string[] }[];
  default?: string;
};
export type Catalog = { sequence: number; generated: string; mapBuild: string; categories: Category[]; items: Item[] };

let cached: Catalog | null = null;
export function loadCatalog(): Catalog {
  if (!cached) {
    const p = path.join(process.cwd(), "public", "catalog", "v1", "catalog.json");
    cached = JSON.parse(readFileSync(p, "utf8")) as Catalog;
  }
  return cached;
}

export type Release = { version: string; date: string; files?: string[] };
export function loadRelease(): Release {
  try {
    return JSON.parse(readFileSync(path.join(process.cwd(), "public", "releases", "latest.json"), "utf8"));
  } catch {
    return { version: "unreleased", date: "" };
  }
}

/** The release signing key the installer pins, as OpenSSH prints its fingerprint. */
export function releaseKeyFingerprint(): string {
  const sh = readFileSync(path.join(process.cwd(), "public", "install.sh"), "utf8");
  const m = sh.match(/RELEASE_KEY="ssh-ed25519 ([A-Za-z0-9+/=]+)/);
  if (!m) return "";
  const digest = createHash("sha256").update(Buffer.from(m[1], "base64")).digest("base64").replace(/=+$/, "");
  return `SHA256:${digest}`;
}

/** SHA-256 of an installer exactly as this site serves it. */
export function installerDigest(name: "install.sh" | "install.ps1" = "install.sh"): string {
  return createHash("sha256").update(readFileSync(path.join(process.cwd(), "public", name))).digest("hex");
}

/**
 * Whether this site can install Outpost on Windows today: the current release
 * was built for Windows and the Windows installer is here to be served. The
 * pages say what is true of the release they are deployed with, so a site
 * deployed before the first Windows release does not promise one.
 */
export function windowsReady(): boolean {
  const files = loadRelease().files ?? [];
  return files.some((f) => f.includes("-windows-")) && existsSync(path.join(process.cwd(), "public", "install.ps1"));
}

export function bytes(n: number): string {
  const units = ["B", "KB", "MB", "GB", "TB"];
  let i = 0;
  let v = n;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  return `${v >= 100 || i === 0 ? v.toFixed(0) : v.toFixed(1)} ${units[i]}`;
}

/** The data the planner needs, kept small. */
export function plannerData() {
  const c = loadCatalog();
  const items: Record<string, { t: string; s: number; k: string; g?: string; r?: number }> = {};
  for (const i of c.items) items[i.id] = { t: i.title, s: i.size, k: i.kind, ...(i.group ? { g: i.group } : {}), ...(i.ramGB ? { r: i.ramGB } : {}) };
  return {
    items,
    categories: c.categories.map((x) => ({ id: x.id, name: x.name, description: x.description, kind: x.kind, tiers: x.tiers, options: x.options, default: x.default })),
  };
}
export type PlannerData = ReturnType<typeof plannerData>;
