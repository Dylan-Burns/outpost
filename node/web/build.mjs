import * as esbuild from "esbuild";
import { mkdir, rm, writeFile, readFile } from "node:fs/promises";
import { createHash } from "node:crypto";
import { fileURLToPath } from "node:url";

// As a path of this system: on Windows the address of a file is not one
// ("/D:/..."), and its folders are parted by "\", which works with "/" too.
const out = fileURLToPath(new URL("../internal/server/ui/dist/", import.meta.url)).replace(/\\/g, "/");
await rm(out, { recursive: true, force: true });
await mkdir(out + "assets", { recursive: true });

// MapLibre 6 runs its tile parsing in a module worker that it loads from a
// file of its own (which imports a shared file). They are copied beside the
// bundle in a folder named for the version, because /assets/ is cached as
// immutable, and the page is told where they are.
const maplibre = JSON.parse(await readFile("node_modules/maplibre-gl/package.json", "utf8")).version;
// As published they use syntax newer than the oldest Safari the dashboard is
// built for (static blocks in classes, which an iPad left on iPadOS 15 cannot
// read: there the map stayed empty). They go through the same rewriting as
// the rest, and the folder's name says so, since browsers keep the old copy.
const target = ["es2020", "safari15"];
const workerDir = `maplibre-gl-${maplibre}-safari15`;
await mkdir(out + "assets/" + workerDir, { recursive: true });
for (const f of ["maplibre-gl-worker.mjs", "maplibre-gl-shared.mjs"]) {
  const src = await readFile(`node_modules/maplibre-gl/dist/${f}`, "utf8");
  const { code } = await esbuild.transform(src, { loader: "js", format: "esm", target, minify: true });
  await writeFile(`${out}assets/${workerDir}/${f}`, code);
}

const result = await esbuild.build({
  entryPoints: { app: "src/main.tsx" },
  bundle: true,
  splitting: true,
  format: "esm",
  outdir: out + "assets",
  entryNames: "[name]-[hash]",
  chunkNames: "chunk-[hash]",
  assetNames: "[name]-[hash]",
  minify: true,
  sourcemap: false,
  target,
  jsx: "automatic",
  jsxImportSource: "preact",
  metafile: true,
  legalComments: "linked",
  // The two typefaces travel inside the program: an Outpost has no internet to fetch them from.
  loader: { ".woff2": "file" },
  define: { "process.env.NODE_ENV": '"production"', __MAPLIBRE_WORKER__: JSON.stringify(`/assets/${workerDir}/maplibre-gl-worker.mjs`) },
  logLevel: "warning",
});

const outputs = Object.keys(result.metafile.outputs).map((p) => p.split("/assets/")[1]);
const js = outputs.find((p) => p.startsWith("app-") && p.endsWith(".js"));
const css = outputs.filter((p) => p.endsWith(".css") && p.startsWith("app-"));
const html = (await readFile("src/index.html", "utf8"))
  .replace("<!--CSS-->", css.map((c) => `<link rel="stylesheet" href="/assets/${c}">`).join(""))
  .replace("<!--JS-->", `<script type="module" src="/assets/${js}"></script>`);
await writeFile(out + "index.html", html);
await writeFile(out + "favicon.svg", await readFile("src/favicon.svg"));
// What an iPhone or iPad reads when the page is added to the Home Screen
// (tests/e2e/icons.mjs draws the icons from the favicon).
for (const f of ["icon-180.png", "icon-512.png", "manifest.webmanifest"]) await writeFile(out + f, await readFile("src/" + f));
const total = Object.values(result.metafile.outputs).reduce((n, o) => n + o.bytes, 0);
console.log(`dashboard built: ${outputs.length} files, ${(total / 1024).toFixed(0)} KiB`);
